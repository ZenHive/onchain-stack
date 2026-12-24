defmodule Onchain.RPC.NodePreflightIntegrationTest do
  use ExUnit.Case, async: true

  alias Onchain.RPC
  alias Onchain.RPC.Capabilities
  alias Onchain.RPCCase

  @moduletag :integration

  @mainnet_chain_id 1
  # EIP-2124 fork id of the mainnet fork active since 2026-01-07. Update it when
  # mainnet activates its next fork.
  @current_fork_id <<0x07C9462E::32>>

  # Far below any pruning window, so a moving head cannot change the decision.
  @historical_block 18_000_000
  @historical_block_hash <<0x95B198E154ACBFC64109DFD22D8224FE927FD8DFDEDFAE01587674482BA4BAF3::256>>
  # A transfer in @historical_block.
  @historical_transaction "0x6742cd57e6aefce4b96887bb3090371ac49414c6b45a21e43d9e41e0ea9ed5ab"
  @weth "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2"
  @historical_weth_balance 0x2B30B5DBA159D35B4FEC1

  # Wordings observed 2026-12-24: PublicNode "Archive requests require a personal
  # token", Geth "state not available: historical state 0x...", reth "historical
  # state ... is not available". EIP-4444 clients answer "pruned history unavailable".
  @missing_history ~r/archive requests require|historical state|pruned history/i

  @refusal_tags [:method_not_found, :namespace_unavailable, :unavailable]

  describe "archive node" do
    setup do
      %{opts: [rpc_url: RPCCase.rpc_url!()]}
    end

    test "state reaches genesis, and the node serves the historical read", %{opts: opts} do
      capabilities = capabilities!(opts)

      assert capabilities.state.oldest_block == 0
      assert Capabilities.servability(capabilities, :state, @historical_block) == :servable
      assert {:ok, @historical_weth_balance} = RPC.get_balance(@weth, Keyword.put(opts, :block, @historical_block))
    end

    test "proofs have a shorter window than state, and the node refuses the proof", %{opts: opts} do
      capabilities = capabilities!(opts)
      oldest = capabilities.stateproofs.oldest_block

      assert oldest > @historical_block

      assert Capabilities.servability(capabilities, :stateproofs, @historical_block) ==
               {:unservable, {:before_oldest_block, oldest}}

      assert {:error, %{message: "distance to target block exceeds maximum proof window"}} =
               RPC.eth_get_proof(@weth, [], Keyword.put(opts, :block, @historical_block))
    end

    test "a receipt by hash stays unknown even where the node has it", %{opts: opts} do
      capabilities = capabilities!(opts)

      assert Capabilities.servability(capabilities, :receipts, @historical_block) == :servable

      assert Capabilities.servability(capabilities, :receipts_by_hash, @historical_block) ==
               {:unknown, :transaction_index}

      assert {:ok, %{block_number: @historical_block}} = RPC.get_transaction_receipt(@historical_transaction, opts)
    end
  end

  # Observed 2026-12-24. ethereum-rpc.publicnode.com (Geth v1.17.11) serves both
  # methods and reports 128 blocks of state. cloudflare-eth.com refuses both with
  # -32601. Either answer is valid for a hosted endpoint; a timeout, an
  # unclassified error or a report that contradicts the node is not.
  describe "limited endpoint" do
    setup do
      %{opts: [rpc_url: RPCCase.limited_rpc_url!()]}
    end

    test "eth_config identifies the same fork or is refused", %{opts: opts} do
      case RPC.eth_config(opts) do
        {:ok, config} ->
          assert config.current.chain_id == @mainnet_chain_id
          assert config.current.fork_id == @current_fork_id

        refusal ->
          assert_refused(refusal)
      end
    end

    test "eth_capabilities agrees with what the node serves or is refused", %{opts: opts} do
      case RPC.eth_capabilities(opts) do
        {:ok, capabilities} ->
          assert_state_decision(capabilities, opts)
          assert_block_decision(capabilities, opts)

        refusal ->
          assert_refused(refusal)
      end
    end
  end

  # The real head rules out the offline test adapter, whose head is block 42.
  defp capabilities!(opts) do
    assert {:ok, capabilities} = RPC.eth_capabilities(opts)
    assert capabilities.head.number > @historical_block
    capabilities
  end

  defp assert_refused(result) do
    assert {:error, {tag, %{code: code, message: message}}} = result
    assert tag in @refusal_tags
    assert is_integer(code) and is_binary(message)
  end

  defp assert_state_decision(capabilities, opts) do
    balance = RPC.get_balance(@weth, Keyword.put(opts, :block, @historical_block))

    case Capabilities.servability(capabilities, :state, @historical_block) do
      :servable ->
        assert {:ok, @historical_weth_balance} = balance

      {:unservable, {:before_oldest_block, oldest}} ->
        assert oldest == capabilities.state.oldest_block
        assert oldest > @historical_block
        assert_history_refused(balance)
    end
  end

  defp assert_block_decision(capabilities, opts) do
    block = RPC.get_block_by_number(@historical_block, opts)

    case Capabilities.servability(capabilities, :blocks, @historical_block) do
      :servable ->
        assert {:ok, %{number: @historical_block, hash: @historical_block_hash}} = block

      {:unservable, {:before_oldest_block, oldest}} ->
        assert oldest == capabilities.blocks.oldest_block
        assert_history_refused(block)
    end
  end

  # The node must say that it lacks the history. Timeouts, rate limits and other
  # errors do not count. PublicNode sends its JSON-RPC error under HTTP 403, which
  # `send_rpc/3` returns as the raw response.
  defp assert_history_refused({:error, %Req.Response{status: 403, body: body}}) do
    assert %{"error" => %{"code" => code, "message" => message}} = Jason.decode!(body)
    assert_history_refused({:error, %{code: code, message: message}})
  end

  defp assert_history_refused({:error, {:unavailable, %{code: code}}}), do: assert(code == -32_001)

  defp assert_history_refused(result) do
    assert {:error, %{code: code, message: message}} = result
    assert is_integer(code)
    assert message =~ @missing_history
  end
end
