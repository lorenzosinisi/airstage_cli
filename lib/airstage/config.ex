defmodule Airstage.Config do
  @moduledoc """
  Persists the auth token bundle and account region under `~/.airstage/`.

  The token file mirrors the JSON the sign-in endpoint returns
  (`accessToken`, `refreshToken`, `expiresIn`) plus the unix `time` it was
  saved, so we can tell when the access token has expired and refresh it.
  """

  @dir_name ".airstage"
  @token_file "token.json"

  def dir do
    Path.join(System.user_home!(), @dir_name)
  end

  def token_path, do: Path.join(dir(), @token_file)

  @doc "Saves the sign-in/refresh response, stamping it with the current time."
  def save_token(%{} = response, region) do
    File.mkdir_p!(dir())

    data =
      response
      |> Map.put("time", System.system_time(:second))
      |> Map.put("region", region)

    File.write!(token_path(), Jason.encode!(data, pretty: true))
    # Tokens are credentials; keep them readable only by the owner.
    File.chmod(token_path(), 0o600)
    data
  end

  @doc "Returns the stored token bundle, or `nil` if not logged in."
  def load_token do
    case File.read(token_path()) do
      {:ok, contents} -> Jason.decode!(contents)
      {:error, _} -> nil
    end
  end

  @doc "Whether the stored access token is still within its lifetime."
  def access_token_valid?(%{"time" => time, "expiresIn" => expires_in}) do
    System.system_time(:second) < time + expires_in
  end

  def access_token_valid?(_), do: false

  def clear do
    File.rm(token_path())
  end
end
