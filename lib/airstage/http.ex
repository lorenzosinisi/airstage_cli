defmodule Airstage.HTTP do
  @moduledoc """
  Thin JSON HTTP client built on OTP's `:httpc`.

  Keeping the transport on OTP built-ins means the resulting escript is a
  single self-contained binary with no external HTTP-client packaging quirks.
  TLS certificates are verified against the system trust store.
  """

  @user_agent ~c"Mozilla/5.0 (iPhone; CPU iPhone OS 17_4_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

  @doc "Performs a JSON request. Returns `{:ok, decoded_body}` or `{:error, reason}`."
  def request(method, url, headers \\ [], body \\ nil) do
    ensure_started()

    req_headers =
      [{~c"user-agent", @user_agent}] ++
        Enum.map(headers, fn {k, v} -> {to_charlist(k), to_charlist(v)} end)

    request =
      case body do
        nil ->
          {to_charlist(url), req_headers}

        payload ->
          {to_charlist(url), req_headers, ~c"application/json", encode_body(payload)}
      end

    http_opts = [
      ssl: tls_opts(url),
      timeout: 15_000,
      connect_timeout: 15_000
    ]

    opts = [body_format: :binary]

    case :httpc.request(method, request, http_opts, opts) do
      {:ok, {{_proto, status, _phrase}, _resp_headers, resp_body}} ->
        decode_response(status, resp_body)

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  defp encode_body(payload) when is_binary(payload), do: payload
  defp encode_body(payload), do: Jason.encode!(payload)

  defp decode_response(status, body) when status in 200..299 do
    case body do
      "" -> {:ok, %{}}
      _ -> {:ok, Jason.decode!(body)}
    end
  end

  defp decode_response(status, body) do
    detail =
      case Jason.decode(body) do
        {:ok, decoded} -> decoded
        _ -> body
      end

    {:error, {:http, status, detail}}
  end

  defp tls_opts(url) do
    host =
      url
      |> URI.parse()
      |> Map.get(:host)
      |> to_charlist()

    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: host,
      depth: 5,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]
  end

  defp ensure_started do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)
    :ok
  end
end
