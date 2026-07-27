defmodule Pentimento.MixProject do
  use Mix.Project

  def project do
    [
      app: :pentimento,
      version: "0.1.0",
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      name: "Pentimento",
      docs: docs(),
      dialyzer: [plt_add_apps: [:mix]]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:ecto_sql, ">= 3.11.0 and < 3.15.0"},
      {:postgrex, ">= 0.19.0 and < 1.0.0"},
      {:telemetry, "~> 1.1"},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false}
    ]
  end

  defp description do
    "System-versioned temporal tables for Ecto and PostgreSQL"
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"HexDocs" => "https://hexdocs.pm/pentimento"},
      files: ~w(lib priv/sql guides mix.exs README.md LICENSE .formatter.exs)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: ["README.md", "guides/limits.md"]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]
end
