defmodule Onchain.Aave.PoolBuilderIntegrationTest do
  use ExUnit.Case, async: true

  alias Onchain.Aave.Pool
  alias Onchain.ABI
  alias Onchain.EVM
  alias Onchain.Hex
  alias Onchain.RPCCase

  @moduletag :integration
  @block 20_000_000
  @holder "0x28C6c06298d514Db089934071355E5743bf21d60"
  @recipient "0x1111111111111111111111111111111111111111"
  @usdc "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  @a_usdc "0x98C23E9d8f34FEFb1B7BD6a91B7FF122F4e16F5c"
  @amount 1_000_000

  @tag timeout: 180_000
  test "built supply debits the impersonated USDC holder and credits aUSDC to the explicit recipient" do
    opts = [rpc_url: RPCCase.rpc_url!(), block: @block, from: @holder, gas_limit: 1_000_000, timeout_ms: 120_000]
    assert {:ok, %{to: pool, data: supply, value: 0}} = Pool.build_supply(@usdc, @amount, @recipient)
    {:ok, approve} = ABI.encode_hex_call("approve(address,uint256)", [Hex.decode!(pool), @amount])
    {:ok, holder_balance} = ABI.encode_hex_call("balanceOf(address)", [Hex.decode!(@holder)])
    {:ok, recipient_balance} = ABI.encode_hex_call("balanceOf(address)", [Hex.decode!(@recipient)])

    calls = [
      {@usdc, holder_balance},
      {@a_usdc, recipient_balance},
      {@usdc, approve},
      {pool, supply},
      {@usdc, holder_balance},
      {@a_usdc, recipient_balance}
    ]

    assert {:ok, [usdc_before, a_before, approval, deposit, usdc_after, a_after]} = EVM.simulate_batch(calls, opts)
    assert approval.success
    assert deposit.success
    assert balance(usdc_before) - balance(usdc_after) == @amount
    # The scaled aToken balance rounds when converted back through the liquidity index.
    assert abs(balance(a_after) - balance(a_before) - @amount) <= 1
  end

  @spec balance(EVM.tx_result()) :: non_neg_integer()
  defp balance(result) do
    assert result.success
    assert {:ok, [amount]} = ABI.decode_types("(uint256)", result.output)
    amount
  end
end
