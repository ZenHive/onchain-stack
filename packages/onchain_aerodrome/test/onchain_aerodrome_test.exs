defmodule OnchainAerodromeTest do
  use ExUnit.Case, async: true

  test "describe/0 lists every module that declares an api" do
    {:ok, compiled} = :application.get_key(:onchain_aerodrome, :modules)

    documented =
      Enum.filter(compiled, &(Code.ensure_loaded?(&1) and function_exported?(&1, :__api__, 0)))

    listed = Enum.map(OnchainAerodrome.describe(), & &1.module)
    assert documented != []
    assert documented -- listed == []
  end

  test "describe/1 and describe/2 resolve each listed module to functions it exports" do
    for %{module: module} <- OnchainAerodrome.describe() do
      functions = OnchainAerodrome.describe(module)
      assert functions != [], "#{inspect(module)} lists no functions"

      for %{name: name} <- functions do
        assert Keyword.has_key?(module.__info__(:functions), name), "#{inspect(module)}.#{name} is not exported"
        assert %{name: ^name} = OnchainAerodrome.describe(module, name)
      end
    end
  end
end
