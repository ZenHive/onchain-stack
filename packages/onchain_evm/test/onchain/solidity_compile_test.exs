defmodule Onchain.SolidityCompileTest do
  use ExUnit.Case, async: false

  alias Onchain.ABI
  alias Onchain.ABI.FunctionSelector
  alias Onchain.EVM
  alias Onchain.Hex
  alias Onchain.Sleuth
  alias Onchain.Solidity

  require Record

  @source """
  // SPDX-License-Identifier: MIT
  pragma solidity ^0.8.20;
  contract Offset {
      uint256 public offset;
      constructor(uint256 initial) { offset = initial; }
      function add(uint256 x) external view returns (uint256) { return offset + x; }
  }
  """

  test "rejects a 1000-term sum before lowering and executes a normal sum" do
    sum = fn terms ->
      expression = Enum.join(List.duplicate("1", terms), "+")
      "contract C { function f() external pure returns (uint) { return #{expression}; } }"
    end

    assert {:error,
            {:compile_error,
             [
               %{
                 "severity" => "error",
                 "message" => "AST depth limit exceeded",
                 "sourceLocation" => %{"start" => start, "end" => stop}
               }
             ]}} =
             Solidity.compile(sum.(1000))

    assert stop > start

    artifact = Solidity.compile!(sum.(42), evm_version: "cancun")
    [selector] = ABI.parse_specification(artifact.abi)
    address = "0x0000000000000000000000000000000000001000"
    overrides = %{address => %{"code" => artifact.runtime_bytecode}}
    calldata = Hex.encode_hex(ABI.encode(selector, []))

    assert EVM.simulate_call!(address, calldata, rpc_url: fork_rpc(), state_overrides: overrides) ==
             Hex.encode_hex(<<42::256>>)
  end

  test "selects the contract alongside an internal library" do
    source = """
    library L { function twice(uint x) internal pure returns (uint) { return 2 * x; } }
    contract C { function value() external pure returns (uint) { return L.twice(21); } }
    """

    assert {:error, {:compile_error, [%{"message" => "Multiple deployable contracts, specify root_contract"}]}} =
             Solidity.compile(source)

    assert {:ok, %{abi: [%{"name" => "value", "type" => "function"}]}} =
             Solidity.compile(source, root_contract: "C")
  end

  test "Sleuth creates the compiled contract with constructor arguments and calls it in revm" do
    artifact = Solidity.compile!(@source, evm_version: "cancun", optimizer: :gas)
    selectors = ABI.parse_specification(artifact.abi)
    functions = Enum.filter(selectors, &(&1.function_type == :function))
    assert Enum.sort(Enum.map(functions, &FunctionSelector.encode/1)) == ["add(uint256)", "offset()"]

    constructor = Enum.find(selectors, &(&1.function_type == :constructor))
    add = Enum.find(functions, &(&1.function == "add"))
    init = Hex.decode_hex!(artifact.bytecode) <> ABI.encode_constructor(constructor, [37])
    calldata = ABI.encode(add, [5])
    url = fork_rpc()

    # Running the init code as account code returns exactly the runtime image.
    address = "0x0000000000000000000000000000000000001000"
    overrides = %{address => %{"code" => Hex.encode_hex(init)}}
    assert EVM.simulate_call!(address, "0x", rpc_url: url, state_overrides: overrides) == artifact.runtime_bytecode
    refute artifact.bytecode == artifact.runtime_bytecode

    # query/3 reads the default endpoint, so this test runs synchronously.
    previous = Application.fetch_env(:cartouche, :ethereum_node)

    on_exit(fn ->
      case previous do
        {:ok, node} -> Application.put_env(:cartouche, :ethereum_node, node)
        :error -> Application.delete_env(:cartouche, :ethereum_node)
      end
    end)

    Application.put_env(:cartouche, :ethereum_node, url)
    assert {:ok, 42} = Sleuth.query(init, calldata, add)
  end

  # The Rust fork provider uses HTTP even with overrides. Serve an empty local
  # fork and execute the actual bundled Sleuth helper for the outer eth_call.
  defp fork_rpc do
    {:ok, _} = Application.ensure_all_started(:inets)

    {:ok, server} =
      :inets.start(:httpd,
        port: 0,
        bind_address: {127, 0, 0, 1},
        server_name: ~c"localhost",
        server_root: ~c".",
        document_root: ~c".",
        modules: [__MODULE__]
      )

    on_exit(fn -> :inets.stop(:httpd, server) end)
    port = Keyword.fetch!(:httpd.info(server), :port)
    "http://127.0.0.1:#{port}"
  end

  Record.defrecordp(:mod, Record.extract(:mod, from_lib: "inets/include/httpd.hrl"))

  @doc false
  def unquote(:do)(mod(entity_body: request, config_db: config)) do
    port = :httpd_util.lookup(config, :port)
    %{"id" => id, "method" => method} = msg = request |> IO.iodata_to_binary() |> JSON.decode!()
    body = JSON.encode!(%{jsonrpc: "2.0", id: id, result: rpc(method, msg["params"], "http://127.0.0.1:#{port}")})
    headers = [code: 200, content_type: ~c"application/json", content_length: Integer.to_charlist(byte_size(body))]
    {:proceed, [response: {:response, headers, body}]}
  end

  defp rpc("eth_call", [%{"to" => to, "data" => data} | _], url) do
    helper = :onchain |> Application.app_dir("priv/Sleuth.json") |> File.read!() |> JSON.decode!()

    EVM.simulate_call!(to, data,
      rpc_url: url,
      state_overrides: %{to => %{"code" => helper["deployedBytecode"]["object"]}}
    )
  end

  defp rpc("eth_chainId", _, _), do: "0x1"
  defp rpc("eth_getCode", _, _), do: "0x"
  defp rpc(method, _, _) when method in ["eth_getTransactionCount", "eth_getBalance", "eth_getStorageAt"], do: "0x0"

  defp rpc("eth_getBlockByNumber", _, _) do
    zero = Hex.encode_hex(<<0::256>>)

    %{
      number: "0x1312d00",
      timestamp: "0x665ba000",
      gasLimit: "0x1c9c380",
      gasUsed: "0x0",
      hash: zero,
      parentHash: zero,
      sha3Uncles: zero,
      miner: Hex.encode_hex(<<0::160>>),
      stateRoot: zero,
      transactionsRoot: zero,
      receiptsRoot: zero,
      logsBloom: Hex.encode_hex(<<0::2048>>),
      difficulty: "0x0",
      extraData: "0x",
      mixHash: zero,
      nonce: "0x0000000000000000",
      transactions: [],
      uncles: []
    }
  end
end
