defmodule Mix.Tasks.Coverage.Gate do
  @shortdoc "Enforce per-module coverage tiers"
  @moduledoc """
  Fails when any module in a `mix test.json --cover` report is below its tier.

  `Onchain.Aerodrome.Analytics.*` and `Onchain.Aerodrome.Math.*` require 95%;
  every other project module requires 80%.

      mix test.json --cover --exclude integration --output cover/test.json
      mix coverage.gate

  Reads `cover/test.json` unless another report path is given. A missing report
  or one without modules is a failure, not a pass; so is a module entry without
  a name or a numeric percentage.
  """
  use Mix.Task

  @default_report "cover/test.json"
  @critical_namespaces ["Onchain.Aerodrome.Analytics", "Onchain.Aerodrome.Math"]

  @impl Mix.Task
  @spec run([String.t()]) :: :ok
  def run([]), do: run([@default_report])

  def run([path]) do
    modules = read_modules!(path)

    case Enum.filter(modules, &(&1["percentage"] < tier(&1["module"]))) do
      [] ->
        Mix.shell().info("coverage.gate: #{length(modules)} modules meet their tier")

      failures ->
        Mix.raise("coverage.gate: modules below their tier:\n" <> Enum.map_join(failures, "\n", &describe/1))
    end
  end

  @spec read_modules!(Path.t()) :: [map()]
  defp read_modules!(path) do
    case File.read(path) do
      {:ok, content} -> content |> :json.decode() |> modules!(path)
      {:error, reason} -> Mix.raise("coverage.gate: cannot read #{path}: #{:file.format_error(reason)}")
    end
  end

  @spec modules!(map(), Path.t()) :: [map()]
  defp modules!(%{"coverage" => %{"modules" => [_ | _] = modules}}, path) do
    # Any non-number compares greater than a tier, so it would pass unchecked.
    case Enum.reject(modules, &valid_entry?/1) do
      [] -> modules
      malformed -> Mix.raise("coverage.gate: #{path} has malformed module entries: #{inspect(malformed)}")
    end
  end

  defp modules!(_report, path), do: Mix.raise("coverage.gate: #{path} lists no covered modules; run with --cover")

  @spec valid_entry?(term()) :: boolean()
  defp valid_entry?(%{"module" => module, "percentage" => percentage}), do: is_binary(module) and is_number(percentage)
  defp valid_entry?(_entry), do: false

  @spec tier(String.t()) :: 80 | 95
  defp tier(module) do
    if Enum.any?(@critical_namespaces, &(module == &1 or String.starts_with?(module, &1 <> "."))), do: 95, else: 80
  end

  @spec describe(map()) :: String.t()
  defp describe(%{"module" => module, "percentage" => percentage}) do
    "  #{module}: #{percentage}% (requires #{tier(module)}%)"
  end
end
