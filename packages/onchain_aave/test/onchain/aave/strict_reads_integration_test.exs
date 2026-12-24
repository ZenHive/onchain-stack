defmodule Onchain.Aave.StrictReadsIntegrationTest do
  use ExUnit.Case, async: true

  alias Onchain.Aave.DebtToken
  alias Onchain.Aave.Oracle
  alias Onchain.Aave.Pool
  alias Onchain.Aave.UiPoolDataProvider

  @moduletag :integration
  @block 25_800_000
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @user "0xF380B8F1e63e2BEd7CA329CA1FdDbC39B52cC0d3"

  test "pinned V3 WETH and account reads agree across direct, batch and UI responses" do
    opts = [block: @block] ++ Onchain.RPCCase.rpc_opts!()

    assert {:ok, account} = Pool.get_user_account_data(@user, opts)
    assert {:ok, [^account]} = Pool.get_user_account_data_many([@user], opts)
    assert {:ok, token} = Pool.get_reserve_variable_debt_token(@weth, opts)
    assert {:ok, 0} = DebtToken.borrow_allowance(token, @user, @weth, opts)

    assert {:ok, price} = Oracle.get_asset_price(@weth, opts)
    assert price > 0
    assert {:ok, [^price]} = Oracle.get_asset_prices([@weth], opts)
    assert {:ok, source} = Oracle.get_source_of_asset(@weth, opts)
    assert {:ok, %{answer: ^price}} = Oracle.get_latest_round_data(source, opts)

    assert {:ok, assets} = UiPoolDataProvider.get_reserves_list(opts)
    assert @weth in assets
    assert {:ok, {reserves, _}} = UiPoolDataProvider.get_reserves_data(opts)
    assert {:ok, {positions, _}} = UiPoolDataProvider.get_user_reserves_data(@user, opts)
    assert Enum.map(reserves, & &1.underlying_asset) == assets
    assert Enum.map(positions, & &1.underlying_asset) == assets
  end
end
