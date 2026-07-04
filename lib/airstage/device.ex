defmodule Airstage.Device do
  @moduledoc """
  Decoding/encoding of AIRSTAGE device parameters.

  Devices report a flat list of `{name, value}` parameters using Fujitsu's
  internal keys (e.g. `iu_set_tmp`). This module translates between those and
  human-friendly values. Encodings mirror the `pyairstage` reference library.
  """

  # Parameter keys
  @on_off "iu_onoff"
  @op_mode "iu_op_mode"
  @fan_speed "iu_fan_spd"
  @set_temp "iu_set_tmp"
  @indoor_temp "iu_indoor_tmp"
  @outdoor_temp "iu_outdoor_tmp"
  @powerful "iu_powerful"
  @economy "iu_economy"
  @model "iu_model"

  @unavailable "65535"

  @modes %{"auto" => 0, "cool" => 1, "dry" => 2, "fan" => 3, "heat" => 4}
  @mode_names Map.new(@modes, fn {k, v} -> {v, String.upcase(k)} end)

  @fan_speeds %{"auto" => 0, "quiet" => 2, "low" => 5, "medium" => 8, "high" => 11}
  @fan_names %{0 => "AUTO", 2 => "QUIET", 5 => "LOW", 7 => "MEDIUM_LOW",
               8 => "MEDIUM", 9 => "MEDIUM_HIGH", 11 => "HIGH"}

  def mode_names, do: Map.keys(@modes)
  def fan_speed_names, do: Map.keys(@fan_speeds)

  @doc "Flattens a device's `parameters` list into a `%{name => value}` map."
  def params(device) do
    device
    |> Map.get("parameters", [])
    |> Map.new(fn p -> {p["name"], p["value"]} end)
  end

  @doc "Builds a human-readable status map for a device."
  def status(device) do
    p = params(device)

    %{
      id: device["deviceId"],
      name: device["deviceName"] || p["deviceName"] || "(unnamed)",
      model: p[@model] || device["model"],
      connection: device["connectionStatus"],
      power: power(p),
      mode: mode(p),
      fan: fan(p),
      target_temp: target_temp(p),
      indoor_temp: sensor_temp(p[@indoor_temp]),
      outdoor_temp: sensor_temp(p[@outdoor_temp]),
      powerful: boolean(p[@powerful]),
      economy: boolean(p[@economy])
    }
  end

  defp power(p) do
    case p[@on_off] do
      "1" -> "ON"
      "0" -> "OFF"
      _ -> nil
    end
  end

  defp mode(p) do
    with "1" <- p[@on_off] || "0",
         {:ok, raw} <- fetch_int(p[@op_mode]) do
      Map.get(@mode_names, raw, "UNKNOWN")
    else
      "0" -> "OFF"
      _ -> nil
    end
  end

  defp fan(p) do
    with {:ok, raw} <- fetch_int(p[@fan_speed]) do
      Map.get(@fan_names, raw, "UNKNOWN")
    else
      _ -> nil
    end
  end

  # Target temperature is reported in tenths of a degree ("250" => 25.0).
  defp target_temp(p) do
    case fetch_int(p[@set_temp]) do
      {:ok, raw} -> raw / 10
      :error -> nil
    end
  end

  # Indoor/outdoor sensors are reported as (centidegrees + 5000).
  defp sensor_temp(@unavailable), do: nil
  defp sensor_temp(nil), do: nil

  defp sensor_temp(value) do
    case fetch_int(value) do
      {:ok, raw} -> (raw - 5000) / 100
      :error -> nil
    end
  end

  defp boolean(@unavailable), do: nil
  defp boolean("1"), do: "ON"
  defp boolean("0"), do: "OFF"
  defp boolean(_), do: nil

  defp fetch_int(@unavailable), do: :error
  defp fetch_int(nil), do: :error

  defp fetch_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} -> {:ok, int}
      :error -> :error
    end
  end

  defp fetch_int(value) when is_integer(value), do: {:ok, value}

  # --- Encoders: turn user input into {param_name, raw_value} -----------------

  def encode_power(:on), do: {:ok, {@on_off, 1}}
  def encode_power(:off), do: {:ok, {@on_off, 0}}

  def encode_mode(name) do
    case Map.fetch(@modes, String.downcase(name)) do
      {:ok, value} -> {:ok, {@op_mode, value}}
      :error -> {:error, {:invalid_mode, name, mode_names()}}
    end
  end

  def encode_fan(name) do
    case Map.fetch(@fan_speeds, String.downcase(name)) do
      {:ok, value} -> {:ok, {@fan_speed, value}}
      :error -> {:error, {:invalid_fan, name, fan_speed_names()}}
    end
  end

  @doc """
  Encodes a target temperature (°C). Rounded to the nearest 0.5° and converted
  to the tenths-of-a-degree integer the API expects.
  """
  def encode_temp(celsius) when is_number(celsius) do
    if celsius >= 16.0 and celsius <= 30.0 do
      rounded = Float.round(celsius * 2) / 2
      {:ok, {@set_temp, round(rounded * 10)}}
    else
      {:error, {:temp_out_of_range, celsius}}
    end
  end
end
