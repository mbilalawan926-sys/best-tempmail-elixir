defmodule BestTempmail.MixProject do
  use Mix.Project

  @version "1.0.0"
  @source "https://github.com/mbilalawan926-sys/best-tempmail-elixir"

  def project do
    [
      app: :best_tempmail,
      version: @version,
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "Disposable email inboxes for automated tests: wait for the signup email, get the code or the link.",
      package: [
        licenses: ["MIT"],
        links: %{"Website" => "https://best-tempmail.com/api", "GitHub" => @source},
        files: ~w(lib mix.exs README.md LICENSE)
      ],
      docs: [main: "BestTempmail", source_url: @source, source_ref: "v#{@version}"],
      source_url: @source
    ]
  end

  def application do
    [extra_applications: [:logger, :inets, :ssl, :crypto, :public_key]]
  end

  defp deps do
    [{:ex_doc, "~> 0.34", only: :dev, runtime: false}]
  end
end
