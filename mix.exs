defmodule Airstage.MixProject do
  use Mix.Project

  def project do
    [
      app: :airstage_cli,
      version: "0.1.0",
      elixir: "~> 1.16",
      start_permanent: Mix.env() == :prod,
      escript: escript(),
      deps: deps()
    ]
  end

  # `:inets`/`:httpc` + `:ssl` are OTP built-ins, so the escript needs no
  # external HTTP client and packages cleanly as a single binary.
  def application do
    [
      extra_applications: [:logger, :inets, :ssl, :public_key]
    ]
  end

  defp escript do
    [
      main_module: Airstage.CLI,
      name: "airstage"
    ]
  end

  defp deps do
    [
      {:jason, "~> 1.4"}
    ]
  end
end
