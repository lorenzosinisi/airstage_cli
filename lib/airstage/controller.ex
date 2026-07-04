defmodule Airstage.Controller do
  @moduledoc """
  A per-device thermostat control loop (one GenServer per air conditioner).

  On start it puts the unit into the requested mode and target temperature,
  then polls the cloud on an interval and toggles power on/off — bang-bang
  control with a hysteresis band — to hold the measured *indoor* temperature
  near the target:

    * cooling (cool/dry): ON when indoor ≥ target + hysteresis,
                          OFF when indoor ≤ target − hysteresis
    * heating (heat):     ON when indoor ≤ target − hysteresis,
                          OFF when indoor ≥ target + hysteresis
    * auto:               picks cooling/heating each tick from indoor vs target

  Between the band edges it holds the current power state to avoid rapid
  on/off cycling.

  Two mechanisms prevent short-cycling the compressor:

    * **Hysteresis band** — the indoor temperature must drift at least
      `hysteresis` °C past the target before a toggle is even considered
      (default 2.0°C).
    * **Minimum cycle time** — after any power toggle the unit is locked for
      `min_cycle` seconds; toggle requests during that window are deferred
      (default 600s / 10 min).
  """

  use GenServer

  alias Airstage.{API, Device}

  # opts: %{device_id, name, mode, target, interval, hysteresis, min_cycle}
  def start_link(%{} = opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @impl true
  def init(opts) do
    state = %{
      id: opts.device_id,
      name: opts.name,
      mode: opts.mode,
      target: opts.target,
      hysteresis: opts.hysteresis,
      interval_ms: opts.interval * 1000,
      min_cycle_ms: opts.min_cycle * 1000,
      # monotonic ms of the last power toggle, or nil if none yet
      last_toggle_at: nil
    }

    {:ok, state, {:continue, :setup}}
  end

  @impl true
  def handle_continue(:setup, state) do
    with {:ok, {param, value}} <- Device.encode_mode(state.mode) do
      API.set_parameter(state.id, param, value)
    end

    with {:ok, {param, value}} <- Device.encode_temp(state.target) do
      API.set_parameter(state.id, param, value)
    end

    log(
      state,
      "controlling → mode=#{String.upcase(state.mode)} " <>
        "target=#{fmt(state.target)}°C band=±#{state.hysteresis}°C " <>
        "min-cycle=#{div(state.min_cycle_ms, 1000)}s every #{div(state.interval_ms, 1000)}s"
    )

    send(self(), :tick)
    {:noreply, state}
  end

  @impl true
  def handle_info(:tick, state) do
    state = tick(state)
    Process.send_after(self(), :tick, state.interval_ms)
    {:noreply, state}
  end

  defp tick(state) do
    case read_device(state.id) do
      {:ok, status} ->
        evaluate(state, status)

      {:error, reason} ->
        log(state, "skip — #{inspect(reason)}")
        state
    end
  end

  defp read_device(id) do
    case API.get_devices() do
      {:ok, devices} ->
        case Enum.find(devices, &(&1["deviceId"] == id)) do
          nil -> {:error, :device_gone}
          device -> {:ok, Device.status(device)}
        end

      {:error, _} = err ->
        err
    end
  end

  defp evaluate(state, %{indoor_temp: nil}) do
    log(state, "no indoor temperature reading (offline?) — holding")
    state
  end

  defp evaluate(state, status) do
    indoor = status.indoor_temp
    polarity = polarity(state.mode, indoor, state.target)
    decision = decide(polarity, indoor, state.target, state.hysteresis)
    act(state, decision, status.power, indoor)
  end

  defp polarity("heat", _indoor, _target), do: :heating
  defp polarity("cool", _indoor, _target), do: :cooling
  defp polarity("dry", _indoor, _target), do: :cooling
  defp polarity("auto", indoor, target) when indoor >= target, do: :cooling
  defp polarity("auto", _indoor, _target), do: :heating

  defp decide(:cooling, indoor, target, h) do
    cond do
      indoor >= target + h -> :on
      indoor <= target - h -> :off
      true -> :hold
    end
  end

  defp decide(:heating, indoor, target, h) do
    cond do
      indoor <= target - h -> :on
      indoor >= target + h -> :off
      true -> :hold
    end
  end

  defp act(state, decision, power, indoor) do
    summary =
      "indoor=#{fmt(indoor)}°C target=#{fmt(state.target)}°C power=#{power || "?"}"

    case {decision, power} do
      {:on, "ON"} ->
        log(state, "#{summary} → already ON")
        state

      {:on, _} ->
        toggle(state, :on, summary)

      {:off, "OFF"} ->
        log(state, "#{summary} → already OFF")
        state

      {:off, _} ->
        toggle(state, :off, summary)

      {:hold, _} ->
        log(state, "#{summary} → within band, holding")
        state
    end
  end

  # Toggles power, unless we are still inside the minimum-cycle cooldown window
  # from the previous toggle, in which case we defer to protect the compressor.
  defp toggle(state, target_power, summary) do
    now = System.monotonic_time(:millisecond)

    if cooldown_elapsed?(state, now) do
      value = if target_power == :on, do: 1, else: 0
      log(state, "#{summary} → turning #{label(target_power)}")
      API.set_parameter(state.id, "iu_onoff", value)
      %{state | last_toggle_at: now}
    else
      remaining = div(state.min_cycle_ms - (now - state.last_toggle_at), 1000)

      log(
        state,
        "#{summary} → want #{label(target_power)} but min-cycle cooldown " <>
          "(#{remaining}s left) — holding"
      )

      state
    end
  end

  defp cooldown_elapsed?(%{last_toggle_at: nil}, _now), do: true

  defp cooldown_elapsed?(%{last_toggle_at: last, min_cycle_ms: min}, now),
    do: now - last >= min

  defp label(:on), do: "ON"
  defp label(:off), do: "OFF"

  defp fmt(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 1)
  defp fmt(n), do: to_string(n)

  defp log(state, msg) do
    ts = Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
    IO.puts("[#{ts}] #{state.name}: #{msg}")
  end
end
