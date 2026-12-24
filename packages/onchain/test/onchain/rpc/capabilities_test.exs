defmodule Onchain.RPC.CapabilitiesTest do
  use ExUnit.Case, async: true

  alias Onchain.RPC.Capabilities

  doctest Capabilities

  @head 1_000

  # Every window differs, so reading the wrong resource changes the decision.
  @windows [
    state: {"state", 900},
    stateproofs: {"stateproofs", 990},
    blocks: {"blocks", 100},
    transactions: {"tx", 500},
    receipts: {"receipts", 300},
    logs: {"logs", 700}
  ]

  describe "servability/3" do
    for {resource, {_field, oldest}} <- @windows do
      test "#{resource} is decided by its own window, inclusive at both ends" do
        report = report()

        assert Capabilities.servability(report, unquote(resource), unquote(oldest)) == :servable
        assert Capabilities.servability(report, unquote(resource), @head) == :servable

        assert Capabilities.servability(report, unquote(resource), unquote(oldest) - 1) ==
                 {:unservable, {:before_oldest_block, unquote(oldest)}}

        assert Capabilities.servability(report, unquote(resource), @head + 1) ==
                 {:unservable, {:after_head, @head}}
      end
    end

    test "a disabled resource is unservable without affecting the others" do
      report = report(%{"logs" => %{"disabled" => true}})

      assert Capabilities.servability(report, :logs, @head) == {:unservable, :disabled}
      assert Capabilities.servability(report, :state, @head) == :servable
    end

    test "missing report data is unknown, never servable" do
      assert Capabilities.servability(report(%{"state" => nil}), :state, @head) == {:unknown, :not_reported}

      assert Capabilities.servability(report(%{"state" => %{"disabled" => false}}), :state, @head) ==
               {:unknown, :not_reported}

      assert Capabilities.servability(report(%{"head" => nil}), :state, @head) == {:unknown, :not_reported}
    end

    test "oldest_block decides even when the delete strategy implies a different window" do
      # Reported by https://1rpc.io/eth on 2026-12-24: the
      # receipts boundary is not head - retentionBlocks.
      report =
        Capabilities.deserialize(%{
          "head" => %{"number" => "0x1976694"},
          "receipts" => %{
            "disabled" => false,
            "oldestBlock" => "0x196a590",
            "deleteStrategy" => %{"type" => "window", "retentionBlocks" => "0x2750"}
          }
        })

      assert Capabilities.servability(report, :receipts, 0x196A590) == :servable

      assert Capabilities.servability(report, :receipts, 0x196A58F) ==
               {:unservable, {:before_oldest_block, 0x196A590}}
    end

    test "a malformed disabled flag is unknown, never treated as enabled" do
      for disabled <- ["true", "false", 0, 1] do
        report = report(%{"state" => %{"disabled" => disabled, "oldestBlock" => "0x0"}})

        assert Capabilities.servability(report, :state, @head) == {:unknown, :invalid_report}
      end

      report = report(%{"receipts" => %{"disabled" => "true", "oldestBlock" => "0x0"}})

      assert Capabilities.servability(report, :receipts_by_hash, @head) == {:unknown, :invalid_report}
    end

    test "malformed block numbers in the report are unknown" do
      for {oldest, head} <- [{-1, 10}, {0.0, 10}, {"0", 10}, {0, 10.0}, {0, "10"}, {-2, -1}, {11, 10}] do
        report = %Capabilities{
          head: %Capabilities.Head{number: head},
          state: %Capabilities.Resource{disabled: false, oldest_block: oldest}
        }

        assert Capabilities.servability(report, :state, 5) == {:unknown, :invalid_report}
      end
    end

    test "an omitted disabled flag does not hide a valid window" do
      report = report(%{"state" => %{"oldestBlock" => "0x384"}})

      assert Capabilities.servability(report, :state, 900) == :servable
      assert Capabilities.servability(report, :state, 899) == {:unservable, {:before_oldest_block, 900}}
    end

    test "rejects an unknown resource and anything but a non-negative integer block" do
      assert_raise FunctionClauseError, fn -> Capabilities.servability(report(), :tx, @head) end

      for resource <- [:state, :receipts_by_hash], block <- ["latest", -1, 950.0, nil] do
        # Function.identity/1 keeps the type checker from flagging the deliberate misuse.
        assert_raise FunctionClauseError, fn ->
          Capabilities.servability(report(), resource, Function.identity(block))
        end
      end
    end
  end

  describe "servability/3 for receipts by hash (go-ethereum#35781)" do
    # Report and block from the issue (Geth v1.17.5). The node returned null from
    # eth_getTransactionReceipt for a transaction in this block, and the receipts
    # from eth_getBlockReceipts. The issue does not quote the head;
    # it is derived here from the index tail plus its retention.
    @issue_block 19_441_115
    @issue_report %{
      "head" => %{"number" => "0x18d5937"},
      "tx" => %{
        "disabled" => false,
        "oldestBlock" => "0x1697d88",
        "deleteStrategy" => %{"type" => "window", "retentionBlocks" => "0x23dbb0"}
      },
      "receipts" => %{"disabled" => false, "oldestBlock" => "0x0"},
      "blocks" => %{"disabled" => false, "oldestBlock" => "0x0"}
    }

    test "a block inside the reported receipts window is unknown, not servable" do
      report = Capabilities.deserialize(@issue_report)

      assert Capabilities.servability(report, :receipts, @issue_block) == :servable
      assert Capabilities.servability(report, :receipts_by_hash, @issue_block) == {:unknown, :transaction_index}

      assert Capabilities.servability(report, :transactions, @issue_block) ==
               {:unservable, {:before_oldest_block, 0x1697D88}}
    end

    test "a full transaction index in the report does not make it servable" do
      report = report(%{"tx" => %{"disabled" => false, "oldestBlock" => "0x0"}})

      assert Capabilities.servability(report, :receipts_by_hash, @head) == {:unknown, :transaction_index}
    end

    test "a block the receipts window already rules out stays unservable" do
      assert Capabilities.servability(report(), :receipts_by_hash, 299) ==
               {:unservable, {:before_oldest_block, 300}}

      assert Capabilities.servability(report(), :receipts_by_hash, @head + 1) ==
               {:unservable, {:after_head, @head}}

      assert Capabilities.servability(report(%{"receipts" => nil}), :receipts_by_hash, @head) ==
               {:unknown, :not_reported}
    end
  end

  defp report(overrides \\ %{}) do
    @windows
    |> Map.new(fn {_resource, {field, oldest}} ->
      {field, %{"disabled" => false, "oldestBlock" => Onchain.Hex.from_integer(oldest)}}
    end)
    |> Map.put("head", %{"number" => Onchain.Hex.from_integer(@head)})
    |> Map.merge(overrides)
    |> Capabilities.deserialize()
  end
end
