defmodule Mix.Tasks.Coverage.GateTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias Mix.Tasks.Coverage.Gate

  @moduletag :tmp_dir

  test "passes when every module is exactly at its tier", %{tmp_dir: dir} do
    path =
      report(dir, [
        {"Onchain.Aerodrome.Analytics.Apr", 95.0},
        {"Onchain.Aerodrome.Math", 95.0},
        {"Onchain.Aerodrome.Math.TickMath", 95.0},
        {"Onchain.Aerodrome.Epoch", 80.0}
      ])

    assert capture_io(fn -> assert :ok = Gate.run([path]) end) =~ "4 modules"
  end

  for module <- ["Analytics", "Analytics.Apr", "Math", "Math.TickMath"] do
    test "requires 95% for #{module}", %{tmp_dir: dir} do
      name = "Onchain.Aerodrome.#{unquote(module)}"
      path = report(dir, [{name, 94.99}])

      error = assert_raise Mix.Error, fn -> Gate.run([path]) end
      assert error.message =~ "#{name}: 94.99% (requires 95%)"
    end
  end

  test "requires 80% elsewhere, including names that only resemble a critical namespace", %{tmp_dir: dir} do
    path =
      report(dir, [
        {"Onchain.Aerodrome.Epoch", 79.99},
        {"Onchain.Aerodrome.Mathematics", 80.0},
        {"Mix.Tasks.Aerodrome.CaptureFixtures", 12.5}
      ])

    error = assert_raise Mix.Error, fn -> Gate.run([path]) end
    assert error.message =~ "Onchain.Aerodrome.Epoch: 79.99% (requires 80%)"
    assert error.message =~ "Mix.Tasks.Aerodrome.CaptureFixtures: 12.5% (requires 80%)"
    refute error.message =~ "Mathematics"
  end

  test "fails when the report is missing", %{tmp_dir: dir} do
    path = Path.join(dir, "absent.json")
    assert_raise Mix.Error, ~r/cannot read .*absent\.json: no such file/, fn -> Gate.run([path]) end
  end

  test "fails when the report lists zero modules", %{tmp_dir: dir} do
    assert_raise Mix.Error, ~r/lists no covered modules/, fn -> Gate.run([report(dir, [])]) end
  end

  test "fails when the report was written without --cover", %{tmp_dir: dir} do
    path = Path.join(dir, "report.json")
    File.write!(path, ~s({"summary": {"result": "passed"}}))
    assert_raise Mix.Error, ~r/lists no covered modules/, fn -> Gate.run([path]) end
  end

  for {label, entry} <- [
        {"a missing percentage", %{module: "Onchain.Aerodrome.Math"}},
        {"a null percentage", %{module: "Onchain.Aerodrome.Math", percentage: nil}},
        {"a string percentage", %{module: "Onchain.Aerodrome.Math", percentage: "10.0"}},
        {"a missing module", %{percentage: 100.0}},
        {"a null module", %{module: nil, percentage: 100.0}}
      ] do
    test "fails on an entry with #{label}", %{tmp_dir: dir} do
      valid = %{module: "Onchain.Aerodrome.Epoch", percentage: 100.0}
      path = write_entries(dir, [valid, unquote(Macro.escape(entry))])

      assert_raise Mix.Error, ~r/malformed module entries/, fn -> Gate.run([path]) end
    end
  end

  defp report(dir, modules) do
    write_entries(dir, for({module, percentage} <- modules, do: %{module: module, percentage: percentage}))
  end

  defp write_entries(dir, entries) do
    path = Path.join(dir, "report.json")
    File.write!(path, Jason.encode!(%{coverage: %{modules: entries}}))
    path
  end
end
