defmodule Airstage.CLI do
  @moduledoc """
  Command-line interface for controlling Fujitsu AIRSTAGE air conditioners.
  """

  alias Airstage.{API, Config, Device}

  def main(argv) do
    {opts, args, _} =
      OptionParser.parse(argv,
        switches: [
          email: :string,
          password: :string,
          country: :string,
          region: :string,
          device: :string,
          interval: :integer,
          hysteresis: :float,
          min_cycle: :integer,
          help: :boolean
        ],
        aliases: [d: :device, i: :interval, h: :help]
      )

    if opts[:help] do
      print_usage()
    else
      dispatch(args, opts)
    end
  end

  defp dispatch(["login"], opts), do: login(opts)
  defp dispatch(["logout"], _opts), do: logout()
  defp dispatch(["devices"], _opts), do: list_devices()
  defp dispatch(["status"], opts), do: status(opts[:device])
  defp dispatch(["status", device], _opts), do: status(device)

  defp dispatch(["on"], opts), do: set_power(:on, opts[:device])
  defp dispatch(["on", device], _opts), do: set_power(:on, device)
  defp dispatch(["off"], opts), do: set_power(:off, opts[:device])
  defp dispatch(["off", device], _opts), do: set_power(:off, device)

  defp dispatch(["mode", mode], opts), do: set_mode(mode, opts[:device])
  defp dispatch(["mode", mode, device], _opts), do: set_mode(mode, device)

  defp dispatch(["fan", speed], opts), do: set_fan(speed, opts[:device])
  defp dispatch(["fan", speed, device], _opts), do: set_fan(speed, device)

  defp dispatch(["temp", value], opts), do: set_temp(value, opts[:device])
  defp dispatch(["temp", value, device], _opts), do: set_temp(value, device)

  defp dispatch(["set", name, value], opts), do: set_raw(name, value, opts[:device])
  defp dispatch(["set", name, value, device], _opts), do: set_raw(name, value, device)

  @control_modes ~w(auto cool dry heat)

  defp dispatch([mode, temp], opts) when mode in @control_modes,
    do: start_control(mode, temp, opts[:device], opts)

  defp dispatch([mode, temp, device], opts) when mode in @control_modes,
    do: start_control(mode, temp, device, opts)

  defp dispatch([], _opts), do: print_usage()
  defp dispatch(["help"], _opts), do: print_usage()

  defp dispatch(other, _opts) do
    error("Unknown command: #{Enum.join(other, " ")}")
    print_usage()
  end

  # --- Commands ---------------------------------------------------------------

  defp login(opts) do
    email = opts[:email] || System.get_env("AIRSTAGE_EMAIL") || prompt("Email: ")

    password =
      opts[:password] || System.get_env("AIRSTAGE_PASSWORD") ||
        prompt_hidden("Password: ")

    country =
      opts[:country] || System.get_env("AIRSTAGE_COUNTRY") ||
        prompt("Country (e.g. Italy): ")

    region =
      (opts[:region] || System.get_env("AIRSTAGE_REGION") ||
         prompt("Region [eu/us] (default eu): "))
      |> default("eu")
      |> String.downcase()

    case API.sign_in(String.trim(email), password, String.trim(country), region) do
      {:ok, _token} ->
        ok("Logged in. Token saved to #{Config.token_path()}")

      {:error, reason} ->
        fail("Login failed", reason)
    end
  end

  defp logout do
    Config.clear()
    ok("Logged out (token removed).")
  end

  defp list_devices do
    with_devices(fn devices ->
      IO.puts("")

      Enum.each(devices, fn device ->
        s = Device.status(device)
        IO.puts("  #{bold(s.name)}  [#{s.id}]")
        IO.puts("    model: #{s.model || "?"}   connection: #{s.connection || "?"}")
      end)

      IO.puts("\n#{length(devices)} device(s).")
    end)
  end

  defp status(identifier) do
    with {:ok, device} <- resolve_device(identifier) do
      print_status(Device.status(device))
    end
    |> report()
  end

  defp set_power(state, identifier) do
    {:ok, change} = Device.encode_power(state)
    apply_change(identifier, change, "Power #{state}")
  end

  defp set_mode(mode, identifier) do
    case Device.encode_mode(mode) do
      {:ok, change} -> apply_change(identifier, change, "Mode → #{String.upcase(mode)}")
      {:error, reason} -> fail("Invalid mode", reason)
    end
  end

  defp set_fan(speed, identifier) do
    case Device.encode_fan(speed) do
      {:ok, change} -> apply_change(identifier, change, "Fan → #{String.upcase(speed)}")
      {:error, reason} -> fail("Invalid fan speed", reason)
    end
  end

  defp set_temp(value, identifier) do
    case Float.parse(value) do
      {celsius, _} ->
        case Device.encode_temp(celsius) do
          {:ok, change} -> apply_change(identifier, change, "Target temp → #{celsius}°C")
          {:error, reason} -> fail("Invalid temperature", reason)
        end

      :error ->
        error("Temperature must be a number, got: #{value}")
    end
  end

  defp set_raw(name, value, identifier) do
    apply_change(identifier, {name, value}, "#{name} → #{value}")
  end

  # Starts a thermostat control loop (one GenServer per device) and blocks.
  defp start_control(mode, temp_str, identifier, opts) do
    with {:ok, _} <- Device.encode_mode(mode),
         {:ok, target} <- parse_temp(temp_str),
         {:ok, devices} <- control_targets(identifier) do
      params = %{
        mode: mode,
        target: target,
        interval: max(opts[:interval] || 60, 10),
        # default ±2°C drift before acting; min 1 toggle per 10 min
        hysteresis: opts[:hysteresis] || 2.0,
        min_cycle: max(opts[:min_cycle] || 600, 30)
      }

      run_loop(devices, params)
    end
    |> report()
  end

  defp run_loop(devices, params) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    Enum.each(devices, fn device ->
      opts =
        Map.merge(params, %{
          device_id: device["deviceId"],
          name: device["deviceName"] || device["deviceId"]
        })

      child = %{
        id: {Airstage.Controller, device["deviceId"]},
        start: {Airstage.Controller, :start_link, [opts]},
        restart: :transient
      }

      {:ok, _pid} = DynamicSupervisor.start_child(sup, child)
    end)

    ok(
      "Controlling #{length(devices)} device(s) — mode #{String.upcase(params.mode)} @ " <>
        "#{params.target}°C (±#{params.hysteresis}°C band, #{params.min_cycle}s min-cycle), " <>
        "polling every #{params.interval}s. Press Ctrl-C twice to stop.\n"
    )

    Process.sleep(:infinity)
  end

  defp control_targets(nil) do
    case API.get_devices() do
      {:ok, []} -> {:error, :no_devices}
      {:ok, devices} -> {:ok, devices}
      {:error, _} = err -> err
    end
  end

  defp control_targets(identifier) do
    with {:ok, device} <- resolve_device(identifier), do: {:ok, [device]}
  end

  defp parse_temp(str) do
    case Float.parse(str) do
      {celsius, _} ->
        with {:ok, _} <- Device.encode_temp(celsius), do: {:ok, celsius}

      :error ->
        {:error, {:not_a_number, str}}
    end
  end

  # --- Helpers ----------------------------------------------------------------

  defp apply_change(identifier, {name, value}, description) do
    with {:ok, device} <- resolve_device(identifier),
         id = device["deviceId"],
         {:ok, _resp} <- API.set_parameter(id, name, value) do
      ok("#{description} requested on #{device["deviceName"] || id}.")
      IO.puts("  (the unit applies changes asynchronously; run `airstage status` to confirm)")
    end
    |> report()
  end

  defp with_devices(fun) do
    case API.get_devices() do
      {:ok, []} -> error("No devices found on this account.")
      {:ok, devices} -> fun.(devices)
      {:error, reason} -> fail("Could not fetch devices", reason)
    end
  end

  defp resolve_device(identifier) do
    case API.get_devices() do
      {:ok, []} ->
        {:error, :no_devices}

      {:ok, [only]} when identifier in [nil, ""] ->
        {:ok, only}

      {:ok, _devices} when identifier in [nil, ""] ->
        {:error, :ambiguous_device}

      {:ok, devices} ->
        match =
          Enum.find(devices, fn d ->
            d["deviceId"] == identifier or
              String.downcase(d["deviceName"] || "") == String.downcase(identifier)
          end)

        if match, do: {:ok, match}, else: {:error, {:device_not_found, identifier}}

      {:error, _} = err ->
        err
    end
  end

  # `report/1` lets command pipelines return an `{:error, _}` that we render once.
  defp report(:ok), do: :ok
  defp report({:error, reason}), do: fail("Error", reason)
  defp report(_), do: :ok

  defp print_status(s) do
    IO.puts("")
    IO.puts("  #{bold(s.name)}  [#{s.id}]")
    line("Connection", s.connection)
    line("Model", s.model)
    line("Power", s.power)
    line("Mode", s.mode)
    line("Fan", s.fan)
    line("Target temp", s.target_temp && "#{s.target_temp}°C")
    line("Indoor temp", s.indoor_temp && "#{s.indoor_temp}°C")
    line("Outdoor temp", s.outdoor_temp && "#{s.outdoor_temp}°C")
    line("Powerful", s.powerful)
    line("Economy", s.economy)
    IO.puts("")
  end

  defp line(_label, nil), do: :ok
  defp line(label, value), do: IO.puts("    #{String.pad_trailing(label <> ":", 14)} #{value}")

  # --- Input prompts ----------------------------------------------------------

  defp prompt(label) do
    IO.write(label)
    IO.read(:stdio, :line) |> to_string() |> String.trim_trailing("\n")
  end

  # Hides typed characters using the terminal's `stty` when available.
  defp prompt_hidden(label) do
    IO.write(label)
    echo_was_off? = match?({_, 0}, System.cmd("stty", ["-echo"], stderr_to_stdout: true))
    value = IO.read(:stdio, :line) |> to_string() |> String.trim_trailing("\n")
    if echo_was_off?, do: System.cmd("stty", ["echo"], stderr_to_stdout: true)
    IO.write("\n")
    value
  end

  defp default(value, fallback) do
    case String.trim(value) do
      "" -> fallback
      v -> v
    end
  end

  # --- Output -----------------------------------------------------------------

  defp ok(msg), do: IO.puts(green("✓ ") <> msg)
  defp error(msg), do: IO.puts(:stderr, red("✗ ") <> msg)

  defp fail(context, reason) do
    error("#{context}: #{format_reason(reason)}")
  end

  defp format_reason(:not_logged_in), do: "not logged in — run `airstage login` first"
  defp format_reason(:no_devices), do: "no devices on this account"

  defp format_reason(:ambiguous_device),
    do: "multiple devices found — specify one with `-d <name|id>`"

  defp format_reason({:device_not_found, id}), do: "device not found: #{id}"
  defp format_reason({:unsupported_region, r}), do: "unsupported region: #{r} (use eu or us)"
  defp format_reason({:invalid_mode, m, valid}), do: "#{m} (valid: #{Enum.join(valid, ", ")})"
  defp format_reason({:invalid_fan, f, valid}), do: "#{f} (valid: #{Enum.join(valid, ", ")})"
  defp format_reason({:temp_out_of_range, t}), do: "#{t}°C (must be 16–30°C)"
  defp format_reason({:not_a_number, s}), do: "expected a temperature number, got: #{s}"

  defp format_reason({:http, 401, _}), do: "unauthorized (401) — credentials may be wrong or expired"
  defp format_reason({:http, status, detail}), do: "HTTP #{status}: #{inspect(detail)}"
  defp format_reason({:transport, reason}), do: "network error: #{inspect(reason)}"
  defp format_reason({:unexpected_response, body}), do: "unexpected response: #{inspect(body)}"
  defp format_reason(other), do: inspect(other)

  # --- Tiny ANSI helpers (no dependency) --------------------------------------

  defp color?, do: IO.ANSI.enabled?()
  defp wrap(code, s), do: if(color?(), do: code <> s <> IO.ANSI.reset(), else: s)
  defp bold(s), do: wrap(IO.ANSI.bright(), to_string(s))
  defp green(s), do: wrap(IO.ANSI.green(), s)
  defp red(s), do: wrap(IO.ANSI.red(), s)

  defp print_usage do
    IO.puts("""
    airstage — control Fujitsu AIRSTAGE air conditioners from the terminal

    USAGE
      airstage <command> [device] [options]

    COMMANDS
      login                 Sign in and store an auth token (~/.airstage/token.json)
      logout                Remove the stored token
      devices               List devices on your account
      status [device]       Show current state of a device
      on  [device]          Turn the unit on
      off [device]          Turn the unit off
      mode <mode> [device]  Set operating mode (#{Enum.join(Device.mode_names(), ", ")})
      fan  <speed> [device] Set fan speed (#{Enum.join(Device.fan_speed_names(), ", ")})
      temp <c> [device]     Set target temperature in °C (16–30, 0.5 steps)
      set <name> <value>    Set a raw API parameter (advanced)
      help                  Show this help

    THERMOSTAT CONTROL (long-running)
      <mode> <c> [device]   Hold a target temperature in a mode by toggling the
                            unit on/off. <mode> is one of: auto, cool, dry, heat.
                            Starts one GenServer per device and keeps running
                            until you press Ctrl-C twice.

                            To avoid short-cycling the compressor, the indoor
                            temperature must drift past the target by the
                            hysteresis band (default ±2°C) before a toggle, and
                            after any toggle the unit is locked for the
                            min-cycle window (default 600s) before it can switch
                            again.

        airstage dry 24                # all units: dry mode, hold ~24°C (±2°C)
        airstage cool 22 -d "Bedroom"  # one unit
        airstage heat 21 -i 120        # poll every 120s
        airstage cool 23 --hysteresis 1.5   # tighter band (±1.5°C)
        airstage cool 23 --min-cycle 900    # at most one toggle / 15 min

    DEVICE SELECTION
      If you have one unit it is selected automatically. Otherwise pass the
      device name or id as the last argument, or use -d/--device.

    OPTIONS
      -d, --device <id|name>   Target a specific device
      -i, --interval <secs>    Poll interval for thermostat control (default 60)
          --hysteresis <c>     Drift in °C past target before toggling (default 2.0)
          --min-cycle <secs>   Minimum time between power toggles (default 600)
          --email <email>      Email for `login`
          --password <pass>    Password for `login`
          --country <country>  Country for `login` (e.g. Italy)
          --region <eu|us>     Region for `login` (default eu)

    ENVIRONMENT
      AIRSTAGE_EMAIL, AIRSTAGE_PASSWORD, AIRSTAGE_COUNTRY, AIRSTAGE_REGION
      can be set instead of being prompted at login.

    EXAMPLES
      airstage login
      airstage devices
      airstage status
      airstage on
      airstage mode cool
      airstage temp 22.5
      airstage fan quiet -d "Living Room"
    """)
  end
end
