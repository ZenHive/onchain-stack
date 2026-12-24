defmodule Onchain.Aave.PoolBuilderTest do
  use ExUnit.Case, async: true

  alias Onchain.Aave.Pool

  @pool "0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2"
  @asset "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
  @owner "0x1234567890123456789012345678901234567890"
  @amount 123_456_789

  # Recorded from AaveSim.Execution (execution.ex at 5159c91) on Ethereum
  # with the inputs above, variable rate mode (2) and referral code 0.
  test "supply matches AaveSim.Execution.supply byte for byte" do
    assert {:ok, %{to: @pool, data: "0x617ba037" <> _ = data, value: 0}} =
             Pool.build_supply(@asset, @amount, @owner)

    assert data == reference(:supply)
  end

  test "borrow matches AaveSim.Execution.borrow byte for byte" do
    assert {:ok, %{to: @pool, data: "0xa415bcad" <> _ = data, value: 0}} =
             Pool.build_borrow(@asset, @amount, @owner, interest_rate_mode: :variable)

    assert data == reference(:borrow)
  end

  # Recorded with cast calldata using the V3 Pool ABI and the same inputs.
  test "repay encodes the variable rate before the debt owner" do
    assert {:ok, %{to: @pool, data: "0x573ade81" <> _ = data, value: 0}} =
             Pool.build_repay(@asset, @amount, @owner)

    assert data == reference(:repay)
  end

  test "withdraw encodes the recipient after the amount" do
    assert {:ok, %{to: @pool, data: "0x69328dec" <> _ = data, value: 0}} =
             Pool.build_withdraw(@asset, @amount, @owner)

    assert data == reference(:withdraw)
  end

  @spec reference(atom()) :: String.t()
  defp reference(operation) do
    __DIR__
    |> Path.join("../../fixtures/pool_#{operation}.hex")
    |> File.read!()
    |> String.trim()
  end
end
