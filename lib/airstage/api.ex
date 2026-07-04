defmodule Airstage.API do
  @moduledoc """
  Client for the Fujitsu AIRSTAGE (residential / "airstage light") cloud API.

  This is the same backend the AIRSTAGE mobile app talks to. Endpoints and the
  request shapes were derived from the open-source `pyairstage` and
  `homebridge-fujitsu-airstage` projects.

      POST /apiv1/users/sign_in
      POST /apiv1/users/me/refresh_token
      GET  /apiv1/devices/all
      POST /apiv1/devices/{id}/set_parameters_request
  """

  alias Airstage.{Config, HTTP}

  @hostnames %{
    "eu" => "bke.euro.airstagelight.com",
    "us" => "bke.us.airstagelight.com"
  }

  @os_version "iOS 17.4.1"

  def regions, do: Map.keys(@hostnames)

  defp base_url(region) do
    case Map.fetch(@hostnames, region) do
      {:ok, host} -> {:ok, "https://#{host}/apiv1"}
      :error -> {:error, {:unsupported_region, region}}
    end
  end

  @doc "Signs in with email/password and persists the returned token bundle."
  def sign_in(email, password, country, region) do
    with {:ok, base} <- base_url(region) do
      body = %{
        "user" => %{
          "email" => email,
          "password" => password,
          "country" => country,
          "language" => "en",
          "deviceToken" => generate_device_token(),
          "ssid" => generate_ssid(),
          "osVersion" => @os_version
        }
      }

      case HTTP.request(:post, base <> "/users/sign_in", [], body) do
        {:ok, %{"accessToken" => _} = resp} -> {:ok, Config.save_token(resp, region)}
        {:ok, other} -> {:error, {:unexpected_response, other}}
        {:error, _} = err -> err
      end
    end
  end

  @doc "Exchanges a refresh token for a fresh access token and persists it."
  def refresh(%{"refreshToken" => refresh_token, "region" => region}) do
    with {:ok, base} <- base_url(region) do
      body = %{"user" => %{"refreshToken" => refresh_token}}

      case HTTP.request(:post, base <> "/users/me/refresh_token", [], body) do
        {:ok, %{"accessToken" => _} = resp} -> {:ok, Config.save_token(resp, region)}
        {:ok, other} -> {:error, {:unexpected_response, other}}
        {:error, _} = err -> err
      end
    end
  end

  @doc """
  Returns a valid access token, signing in via the stored refresh token if the
  current access token has expired. Errors if not logged in.
  """
  def access_token do
    case Config.load_token() do
      nil ->
        {:error, :not_logged_in}

      token ->
        if Config.access_token_valid?(token) do
          {:ok, token["accessToken"], token["region"]}
        else
          with {:ok, refreshed} <- refresh(token) do
            {:ok, refreshed["accessToken"], refreshed["region"]}
          end
        end
    end
  end

  @doc "Lists all devices on the account."
  def get_devices do
    with {:ok, token, region} <- access_token(),
         {:ok, base} <- base_url(region),
         {:ok, resp} <- HTTP.request(:get, base <> "/devices/all?limit=100", auth(token)) do
      {:ok, Map.get(resp, "devices", [])}
    end
  end

  @doc "Requests a single parameter change on a device."
  def set_parameter(device_id, name, value) do
    with {:ok, token, region} <- access_token(),
         {:ok, base} <- base_url(region) do
      body = %{
        "deviceSubId" => 0,
        "parameters" => [%{"name" => to_string(name), "desiredValue" => to_string(value)}]
      }

      HTTP.request(
        :post,
        base <> "/devices/#{device_id}/set_parameters_request",
        auth(token),
        body
      )
    end
  end

  defp auth(token), do: [{"authorization", "Bearer " <> token}]

  # The backend only checks that deviceToken/ssid are well-formed and stable per
  # request; the app generates them randomly, so we do the same.
  defp generate_device_token do
    "#{rand_hex(11)}:#{rand_hex(70)}"
  end

  defp generate_ssid do
    bytes = :crypto.strong_rand_bytes(16)
    <<a::32, b::16, c::16, d::16, e::48>> = bytes

    :io_lib.format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b", [a, b, c, d, e])
    |> List.to_string()
  end

  defp rand_hex(n), do: :crypto.strong_rand_bytes(n) |> Base.encode16(case: :lower)
end
