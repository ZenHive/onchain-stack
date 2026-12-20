defmodule Onchain.SolidityTest do
  use ExUnit.Case, async: true

  alias Onchain.Solidity

  @priv_abis Path.join(:code.priv_dir(:onchain_evm), "abis")
  @priv_contracts Path.join(:code.priv_dir(:onchain_evm), "contracts")

  describe "compile/2" do
    @probe "contract Probe { function value() external pure returns (uint) { 1; return 42; } }"

    test "reports the linked compiler, actual settings and located warnings" do
      assert {:ok, result} = Solidity.compile(@probe, evm_version: "cancun", optimizer: :size, optimizer_runs: 17)
      assert Version.match?(result.compiler_version, "~> 0.3.1")
      assert result.evm_version == "cancun"
      assert result.optimizer == :size
      assert result.optimizer_runs == 17

      assert [%{"severity" => "warning", "message" => "statement has no effect", "sourceLocation" => location}] =
               result.warnings

      assert binary_part(@probe, location["start"], location["end"] - location["start"]) == "1"

      paris = Solidity.compile!(@probe, evm_version: "paris", optimizer: :size, optimizer_runs: 17)
      refute result.runtime_bytecode == paris.runtime_bytecode
      unoptimized = Solidity.compile!(@probe, evm_version: "cancun", optimizer: :none)
      refute result.runtime_bytecode == unoptimized.runtime_bytecode
    end

    test "returns Solar type errors with byte offsets and raises in the bang variant" do
      source = "contract C { uint x = true; }"
      assert {:error, {:compile_error, [diagnostic]}} = Solidity.compile(source)
      assert diagnostic["message"] == "mismatched types"
      assert diagnostic["severity"] == "error"
      assert %{"file" => "<input.sol>", "start" => 22, "end" => 26} = diagnostic["sourceLocation"]
      assert_raise RuntimeError, ~r/mismatched types/, fn -> Solidity.compile!(source) end
    end

    test "selects a named contract and rejects ambiguous input, imports and invalid settings" do
      source = "contract Empty {} " <> @probe

      assert {:error,
              {:compile_error,
               [
                 %{"severity" => "warning"},
                 %{"severity" => "error", "message" => "Multiple deployable contracts, specify root_contract"}
               ]}} =
               Solidity.compile(source)

      assert [%{"name" => "value"}] = Solidity.compile!(source, root_contract: "Probe").abi

      assert {:error, {:compile_error, [%{"message" => "Compilation requires a self-contained source"}]}} =
               Solidity.compile(~s(import "./Other.sol"; contract C {}))

      for opts <- [
            [evm_version: "invalid"],
            [optimizer: :invalid],
            [optimizer_runs: -1],
            [optimizer_runs: 0x10000000000000000],
            [unknown: true]
          ] do
        assert {:error, {:compile_error, reason}} = Solidity.compile(@probe, opts)
        assert is_binary(reason)
      end
    end

    test "enforces source and delimiter limits before compilation while ignoring comments" do
      assert {:error, {:compile_error, "Solidity source exceeds 1048576 bytes"}} =
               Solidity.compile(String.duplicate(" ", 1_048_577))

      nested = String.duplicate("(", 129)
      assert {:error, {:compile_error, [%{"message" => "delimiter nesting limit exceeded"}]}} = Solidity.compile(nested)
      assert {:ok, %{abi: []}} = Solidity.compile("contract C {} // " <> nested)
    end
  end

  describe "parse_abi_json/1" do
    test "parses function with no inputs and single output" do
      json = File.read!(Path.join(@priv_abis, "chainlink_aggregator.json"))
      assert {:ok, abi} = Solidity.parse_abi_json(json)

      decimals = find_function(abi, "decimals")
      assert decimals.name == "decimals"
      assert decimals.signature == "decimals()"
      assert decimals.return_type == "(uint8)"
      assert decimals.state_mutability == "view"
      assert decimals.inputs == []
      assert [%{name: "", ty: "uint8"}] = decimals.outputs
    end

    test "parses function with multiple outputs and mixed types" do
      json = File.read!(Path.join(@priv_abis, "chainlink_aggregator.json"))
      assert {:ok, abi} = Solidity.parse_abi_json(json)

      latest = find_function(abi, "latestRoundData")
      assert latest.signature == "latestRoundData()"
      assert latest.return_type == "(uint80,int256,uint256,uint256,uint80)"
      assert match?([_, _, _, _, _], latest.outputs)
      assert Enum.at(latest.outputs, 0).ty == "uint80"
      assert Enum.at(latest.outputs, 1).ty == "int256"
    end

    test "parses function with address input" do
      json = File.read!(Path.join(@priv_abis, "aave_pool.json"))
      assert {:ok, abi} = Solidity.parse_abi_json(json)

      func = find_function(abi, "getUserAccountData")
      assert func.signature == "getUserAccountData(address)"
      assert func.return_type == "(uint256,uint256,uint256,uint256,uint256,uint256)"
      assert func.state_mutability == "view"
      assert [%{name: "user", ty: "address"}] = func.inputs
      assert match?([_, _, _, _, _, _], func.outputs)
    end

    test "parses nested tuple/struct returns" do
      json = File.read!(Path.join(@priv_abis, "aave_pool.json"))
      assert {:ok, abi} = Solidity.parse_abi_json(json)

      func = find_function(abi, "getReserveData")
      assert func.signature == "getReserveData(address)"

      # The return type wraps the struct in outer parens (function returns one tuple)
      # Inner tuple is the ReserveData struct, first field is ReserveConfigurationMap((uint256))
      assert func.return_type ==
               "(((uint256),uint128,uint128,uint128,uint128,uint128,uint40,uint16,address,address,address,address,uint128,uint128,uint128))"

      # The output should have components for the struct fields
      assert [output] = func.outputs
      assert output.ty == "tuple"
      assert match?([_, _, _, _, _, _, _, _, _, _, _, _, _, _, _], output.components)

      # First component is itself a nested tuple (ReserveConfigurationMap)
      config = Enum.at(output.components, 0)
      assert config.name == "configuration"
      assert config.ty == "tuple"
      assert [%{name: "data", ty: "uint256"}] = config.components
    end

    test "computes correct 4-byte selectors" do
      # balanceOf(address) selector is the well-known 0x70a08231
      erc20_json =
        ~s([{"inputs":[{"name":"account","type":"address"}],"name":"balanceOf","outputs":[{"name":"","type":"uint256"}],"stateMutability":"view","type":"function"}])

      assert {:ok, abi} = Solidity.parse_abi_json(erc20_json)
      func = find_function(abi, "balanceOf")
      assert func.selector == "0x70a08231"
    end

    test "return_type is compatible with Onchain.ABI.decode_response/2" do
      json = File.read!(Path.join(@priv_abis, "chainlink_aggregator.json"))
      assert {:ok, abi} = Solidity.parse_abi_json(json)

      # Verify the return_type for decimals() works with the existing ABI module
      decimals = find_function(abi, "decimals")

      # encode_call should work with the parsed signature
      assert {:ok, _calldata} = Onchain.ABI.encode_hex_call(decimals.signature, [])

      # The selector from encoding should match the parsed selector
      {:ok, calldata} = Onchain.ABI.encode_hex_call(decimals.signature, [])
      # calldata is "0x" + 4-byte selector + params — selector starts at same position
      assert String.slice(calldata, 0, 10) == decimals.selector
    end

    test "parses empty ABI" do
      assert {:ok, abi} = Solidity.parse_abi_json("[]")
      assert abi.functions == []
      assert abi.events == []
      assert abi.errors == []
      assert abi.constructor == nil
    end

    test "returns error for invalid JSON" do
      assert {:error, {:parse_error, reason}} = Solidity.parse_abi_json("not json")
      assert is_binary(reason)
    end

    test "returns error for malformed ABI (valid JSON, wrong structure)" do
      assert {:error, {:parse_error, _reason}} = Solidity.parse_abi_json(~s({"not": "an abi"}))
    end

    test "parses events with indexed parameters" do
      transfer_json =
        ~s([{"anonymous":false,"inputs":[{"indexed":true,"name":"from","type":"address"},{"indexed":true,"name":"to","type":"address"},{"indexed":false,"name":"value","type":"uint256"}],"name":"Transfer","type":"event"}])

      assert {:ok, abi} = Solidity.parse_abi_json(transfer_json)
      assert [event] = abi.events
      assert event.name == "Transfer"
      assert event.signature == "Transfer(address,address,uint256)"
      assert event.anonymous == false
      assert is_binary(event.topic)
      assert String.length(event.topic) == 66
      assert String.starts_with?(event.topic, "0x")

      [from, to, value] = event.inputs
      assert from.name == "from"
      assert from.ty == "address"
      assert from.indexed == true
      assert to.indexed == true
      assert value.indexed == false
    end

    test "parses custom errors" do
      error_json =
        ~s([{"inputs":[{"name":"available","type":"uint256"},{"name":"required","type":"uint256"}],"name":"InsufficientBalance","type":"error"}])

      assert {:ok, abi} = Solidity.parse_abi_json(error_json)
      assert [err] = abi.errors
      assert err.name == "InsufficientBalance"
      assert err.signature == "InsufficientBalance(uint256,uint256)"
      assert is_binary(err.selector)
      assert match?([_, _], err.inputs)
    end

    test "parses constructor" do
      ctor_json = ~s([{"inputs":[{"name":"admin","type":"address"}],"stateMutability":"nonpayable","type":"constructor"}])

      assert {:ok, abi} = Solidity.parse_abi_json(ctor_json)
      assert abi.constructor
      assert abi.constructor.state_mutability == "nonpayable"
      assert [%{name: "admin", ty: "address"}] = abi.constructor.inputs
    end

    test "handles overloaded functions" do
      json = ~s([
        {"inputs":[{"name":"to","type":"address"},{"name":"value","type":"uint256"}],"name":"transfer","outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable","type":"function"},
        {"inputs":[{"name":"from","type":"address"},{"name":"to","type":"address"},{"name":"value","type":"uint256"}],"name":"transfer","outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable","type":"function"}
      ])

      assert {:ok, abi} = Solidity.parse_abi_json(json)
      transfers = Enum.filter(abi.functions, &(&1.name == "transfer"))
      assert match?([_, _], transfers)

      sigs = transfers |> Enum.map(& &1.signature) |> Enum.sort()
      assert "transfer(address,address,uint256)" in sigs
      assert "transfer(address,uint256)" in sigs
    end
  end

  describe "parse_abi_json!/1" do
    test "returns map on success" do
      assert %{functions: _, events: _, errors: _, constructor: _} =
               Solidity.parse_abi_json!("[]")
    end

    test "raises on invalid input" do
      assert_raise RuntimeError, ~r/ABI parse failed/, fn ->
        Solidity.parse_abi_json!("bad")
      end
    end
  end

  describe "parse_abi_file/1" do
    test "reads and parses file" do
      path = Path.join(@priv_abis, "chainlink_aggregator.json")
      assert {:ok, abi} = Solidity.parse_abi_file(path)
      assert match?([_, _, _, _], abi.functions)
    end

    test "returns file_error for missing file" do
      assert {:error, {:file_error, reason}} = Solidity.parse_abi_file("/nonexistent/file.json")
      assert reason =~ "/nonexistent/file.json"
    end
  end

  describe "parse_abi_file!/1" do
    test "returns map on success" do
      path = Path.join(@priv_abis, "chainlink_aggregator.json")
      assert %{functions: funcs} = Solidity.parse_abi_file!(path)
      assert match?([_, _, _, _], funcs)
    end

    test "raises on missing file" do
      assert_raise RuntimeError, ~r/ABI file error/, fn ->
        Solidity.parse_abi_file!("/nonexistent/file.json")
      end
    end

    test "raises on invalid file contents" do
      # Create a temp file with invalid JSON
      path = Path.join(System.tmp_dir!(), "bad_abi.json")
      File.write!(path, "not json")

      assert_raise RuntimeError, ~r/ABI parse failed/, fn ->
        Solidity.parse_abi_file!(path)
      end
    after
      File.rm(Path.join(System.tmp_dir!(), "bad_abi.json"))
    end
  end

  describe "parse_sol/1" do
    test "parses minimal interface with view function" do
      sol = """
      pragma solidity ^0.8.0;
      interface ISimple {
          function decimals() external pure returns (uint8);
      }
      """

      assert {:ok, result} = Solidity.parse_sol(sol)
      assert [func] = result.functions
      assert func.name == "decimals"
      assert func.signature == "decimals()"
      assert func.return_type == "(uint8)"
      assert func.state_mutability == "pure"
      assert func.inputs == []
      assert is_binary(func.selector)
      assert String.starts_with?(func.selector, "0x")
    end

    test "parses interface with struct definitions" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      assert match?([_, _], result.structs)

      user_data = Enum.find(result.structs, &(&1.name == "ITestContract.UserData"))
      assert user_data
      assert match?([_, _, _], user_data.fields)

      field_names = Enum.map(user_data.fields, & &1.name)
      assert "balance" in field_names
      assert "owner" in field_names
      assert "active" in field_names

      balance_field = Enum.find(user_data.fields, &(&1.name == "balance"))
      assert balance_field.ty == "uint256"

      owner_field = Enum.find(user_data.fields, &(&1.name == "owner"))
      assert owner_field.ty == "address"
    end

    test "parses interface with enum" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      assert [status_enum] = result.enums
      assert status_enum.name == "ITestContract.Status"
      assert status_enum.variants == ["Pending", "Active", "Closed"]
    end

    test "parses interface with NatSpec" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      get_user = Enum.find(result.functions, &(&1.name == "getUserData"))
      assert get_user.natspec
      assert get_user.natspec.notice == "Get user data by address"
      assert get_user.natspec.params["user"] == "The user address to query"
      assert get_user.natspec.returns["data"] == "The user's data struct"
    end

    test "functions without NatSpec have nil natspec" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      total = Enum.find(result.functions, &(&1.name == "totalSupply"))
      assert total.natspec == nil
    end

    test "parses empty interface" do
      sol = """
      pragma solidity ^0.8.0;
      interface IEmpty {}
      """

      assert {:ok, result} = Solidity.parse_sol(sol)
      assert result.functions == []
      assert result.events == []
      assert result.errors == []
      assert result.structs == []
      assert result.enums == []
      assert result.constants == []
      assert result.constructor == nil
    end

    test "returns error for invalid Solidity" do
      assert {:error, {:parse_error, _reason}} = Solidity.parse_sol("not solidity {{{")
    end

    test "struct types resolve to tuple in signatures and return_type" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      get_user = Enum.find(result.functions, &(&1.name == "getUserData"))
      # UserData has 3 fields: uint256, address, bool → signature uses tuple
      assert get_user.signature == "getUserData(address)"
      # Return type wraps struct fields in parens
      assert get_user.return_type == "((uint256,address,bool))"

      # Output param should be tuple type with components
      assert [output] = get_user.outputs
      assert output.ty == "tuple"
      assert match?([_, _, _], output.components)
    end

    test "event with struct type resolves to tuple signature and components" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      assert [event] = result.events
      assert event.name == "Updated"
      # Struct expands in signature: Updated((uint256,address,bool))
      assert event.signature == "Updated((uint256,address,bool))"
      assert is_binary(event.topic)
      assert String.starts_with?(event.topic, "0x")

      # Input param has tuple type with components
      assert [input] = event.inputs
      assert input.ty == "tuple"
      assert match?([_, _, _], input.components)
    end

    test "error with struct type resolves to tuple signature and components" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      assert [err] = result.errors
      assert err.name == "BadData"
      # Struct expands in signature: BadData((uint256,address,bool))
      assert err.signature == "BadData((uint256,address,bool))"
      assert is_binary(err.selector)
      assert String.starts_with?(err.selector, "0x")

      # Input param has tuple type with components
      assert [input] = err.inputs
      assert input.ty == "tuple"
      assert match?([_, _, _], input.components)
    end

    test "nested struct resolves recursively" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      get_nested = Enum.find(result.functions, &(&1.name == "getNested"))
      assert get_nested

      # Nested has fields: uint256 id, UserData data
      # UserData expands to (uint256,address,bool)
      # So Nested becomes (uint256,(uint256,address,bool))
      assert get_nested.return_type == "((uint256,(uint256,address,bool)))"

      # Output param is tuple with 2 components
      assert [output] = get_nested.outputs
      assert output.ty == "tuple"
      assert match?([_, _], output.components)

      # Second component (data) is itself a tuple with 3 sub-components
      data_comp = Enum.at(output.components, 1)
      assert data_comp.name == "data"
      assert data_comp.ty == "tuple"
      assert match?([_, _, _], data_comp.components)
    end

    test "parses block-style NatSpec comments" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      name_fn = Enum.find(result.functions, &(&1.name == "name"))
      assert name_fn.natspec
      assert name_fn.natspec.notice == "Get the token name"
      assert name_fn.natspec.returns["name"] == "The token name string"
    end

    test "has all required map keys" do
      sol = File.read!(Path.join(@priv_contracts, "test_interface.sol"))
      assert {:ok, result} = Solidity.parse_sol(sol)

      assert Map.has_key?(result, :functions)
      assert Map.has_key?(result, :events)
      assert Map.has_key?(result, :errors)
      assert Map.has_key?(result, :constructor)
      assert Map.has_key?(result, :structs)
      assert Map.has_key?(result, :enums)
      assert Map.has_key?(result, :constants)
    end
  end

  describe "parse_sol!/1" do
    test "returns map on success" do
      sol = """
      pragma solidity ^0.8.0;
      interface ISimple {
          function decimals() external pure returns (uint8);
      }
      """

      result = Solidity.parse_sol!(sol)
      assert is_map(result)
      assert [func] = result.functions
      assert func.name == "decimals"
    end

    test "raises on invalid input" do
      assert_raise RuntimeError, ~r/Solidity parse failed/, fn ->
        Solidity.parse_sol!("not solidity {{{")
      end
    end
  end

  describe "parse_sol_file/1" do
    test "reads and parses file" do
      path = Path.join(@priv_contracts, "test_interface.sol")
      assert {:ok, result} = Solidity.parse_sol_file(path)
      assert match?([_, _, _, _, _, _], result.functions)
    end

    test "returns file_error for missing file" do
      assert {:error, {:file_error, reason}} = Solidity.parse_sol_file("/nonexistent/file.sol")
      assert reason =~ "/nonexistent/file.sol"
    end
  end

  describe "parse_sol_file!/1" do
    test "returns map on success" do
      path = Path.join(@priv_contracts, "test_interface.sol")
      assert %{functions: funcs} = Solidity.parse_sol_file!(path)
      assert match?([_, _, _, _, _, _], funcs)
    end

    test "raises on missing file" do
      assert_raise RuntimeError, ~r/Solidity file error/, fn ->
        Solidity.parse_sol_file!("/nonexistent/file.sol")
      end
    end
  end

  describe "resolve_sol_file/2" do
    test "resolves a real DefiSaver file graph with relative imports" do
      path =
        Path.join(
          @priv_contracts,
          "real/defisaver-v3-contracts/contracts/interfaces/protocols/aaveV3/IPoolV3.sol"
        )

      assert {:ok, resolution} = Solidity.resolve_sol_file(path)
      assert resolution.root_contract == "IPoolV3"
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "IPoolV3.sol"))
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "DataTypes.sol"))
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "IPoolAddressesProvider.sol"))
      assert String.contains?(resolution.source, "interface IPoolV3")
      assert String.contains?(resolution.source, "library DataTypes")
    end

    test "resolves a real Aave file graph with remappings" do
      path =
        Path.join(
          @priv_contracts,
          "real/aave-v3-periphery/contracts/misc/interfaces/IUiPoolDataProviderV3.sol"
        )

      assert {:ok, resolution} = Solidity.resolve_sol_file(path)
      assert resolution.root_contract == "IUiPoolDataProviderV3"
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "IUiPoolDataProviderV3.sol"))

      assert Enum.any?(
               resolution.files,
               &String.ends_with?(&1, "lib/aave-v3-core/contracts/interfaces/IPoolAddressesProvider.sol")
             )
    end
  end

  describe "parse_sol_file/2 with real fixtures" do
    test "parses DefiSaver relative imports, namespaced structs, and imported contract types" do
      path =
        Path.join(
          @priv_contracts,
          "real/defisaver-v3-contracts/contracts/interfaces/protocols/aaveV3/IPoolV3.sol"
        )

      assert {:ok, result} = Solidity.parse_sol_file(path)

      assert Enum.any?(result.functions, &(&1.name == "getReserveData"))
      refute Enum.any?(result.functions, &(&1.name == "getMarketId"))

      get_reserve_data = Enum.find(result.functions, &(&1.name == "getReserveData"))

      assert get_reserve_data.return_type ==
               "(((uint256),uint128,uint128,uint128,uint128,uint128,uint40,uint16,address,address,address,address,uint128,uint128,uint128))"

      assert [reserve_output] = get_reserve_data.outputs
      assert reserve_output.ty == "tuple"
      assert match?([_, _, _, _, _, _, _, _, _, _, _, _, _, _, _], reserve_output.components)

      configuration = Enum.at(reserve_output.components, 0)
      assert configuration.name == "configuration"
      assert configuration.ty == "tuple"
      assert [%{name: "data", ty: "uint256"}] = configuration.components

      addresses_provider = Enum.find(result.functions, &(&1.name == "ADDRESSES_PROVIDER"))
      assert addresses_provider.return_type == "(address)"
      assert [%{name: "", ty: "address"}] = addresses_provider.outputs
    end

    test "parses Aave remapped imports and canonicalizes imported interface params" do
      path =
        Path.join(
          @priv_contracts,
          "real/aave-v3-periphery/contracts/misc/interfaces/IUiPoolDataProviderV3.sol"
        )

      assert {:ok, result} = Solidity.parse_sol_file(path)

      assert Enum.any?(result.functions, &(&1.name == "getReservesData"))
      refute Enum.any?(result.functions, &(&1.name == "getMarketId"))

      get_reserves_data = Enum.find(result.functions, &(&1.name == "getReservesData"))
      assert get_reserves_data.signature == "getReservesData(address)"
      assert [%{name: "provider", ty: "address"}] = get_reserves_data.inputs
    end
  end

  describe "roundtrip with ABI" do
    test "parsed signatures produce matching selectors when encoded" do
      json = File.read!(Path.join(@priv_abis, "aave_pool.json"))
      assert {:ok, abi} = Solidity.parse_abi_json(json)

      for func <- abi.functions, func.inputs != [] do
        {:ok, calldata} = Onchain.ABI.encode_hex_call(func.signature, dummy_args(func.inputs))
        encoded_selector = String.slice(calldata, 0, 10)

        assert encoded_selector == func.selector,
               "Selector mismatch for #{func.name}: encoded=#{encoded_selector}, parsed=#{func.selector}"
      end
    end
  end

  describe "roundtrip: parse_sol vs parse_abi_json consistency" do
    test "selectors match between sol and abi_json for same contract" do
      # Build a minimal ERC-20 interface in both formats
      sol = """
      pragma solidity ^0.8.0;
      interface IERC20 {
          function balanceOf(address account) external view returns (uint256);
          function transfer(address to, uint256 amount) external returns (bool);
          function decimals() external pure returns (uint8);
      }
      """

      abi_json = ~s([
        {"inputs":[{"name":"account","type":"address"}],"name":"balanceOf","outputs":[{"name":"","type":"uint256"}],"stateMutability":"view","type":"function"},
        {"inputs":[{"name":"to","type":"address"},{"name":"amount","type":"uint256"}],"name":"transfer","outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable","type":"function"},
        {"inputs":[],"name":"decimals","outputs":[{"name":"","type":"uint8"}],"stateMutability":"pure","type":"function"}
      ])

      {:ok, from_sol} = Solidity.parse_sol(sol)
      {:ok, from_json} = Solidity.parse_abi_json(abi_json)

      for json_func <- from_json.functions do
        sol_func = Enum.find(from_sol.functions, &(&1.name == json_func.name))
        assert sol_func, "Function #{json_func.name} not found in sol parse"

        assert sol_func.signature == json_func.signature,
               "Signature mismatch for #{json_func.name}: sol=#{sol_func.signature}, json=#{json_func.signature}"

        assert sol_func.selector == json_func.selector,
               "Selector mismatch for #{json_func.name}: sol=#{sol_func.selector}, json=#{json_func.selector}"

        assert sol_func.return_type == json_func.return_type,
               "Return type mismatch for #{json_func.name}: sol=#{sol_func.return_type}, json=#{json_func.return_type}"
      end
    end

    test "source and JSON ABI agree on nested types, payable/enum/contract canonicalization, selectors, topics, and NatSpec" do
      sol = """
      pragma solidity ^0.8.0;

      interface IToken {
          function totalSupply() external view returns (uint256);
      }

      interface ICanonical {
          struct Inner { uint256 x; }
          struct Outer { Inner inner; uint256[] ys; }
          enum Kind { A, B }

          /// @notice Send value
          /// @param to Recipient
          /// @param kind Token kind
          /// @return ok Success
          function send(address payable to, Kind kind, Outer memory data, IToken token)
              external
              payable
              returns (bool ok);

          event Sent(address indexed to, Kind kind, Outer data);
      }
      """

      abi_json = ~s([
        {
          "inputs": [
            {"name": "to", "type": "address"},
            {"name": "kind", "type": "uint8"},
            {
              "name": "data",
              "type": "tuple",
              "components": [
                {"name": "inner", "type": "tuple", "components": [{"name": "x", "type": "uint256"}]},
                {"name": "ys", "type": "uint256[]"}
              ]
            },
            {"name": "token", "type": "address"}
          ],
          "name": "send",
          "outputs": [{"name": "ok", "type": "bool"}],
          "stateMutability": "payable",
          "type": "function"
        },
        {
          "anonymous": false,
          "inputs": [
            {"indexed": true, "name": "to", "type": "address"},
            {"indexed": false, "name": "kind", "type": "uint8"},
            {
              "indexed": false,
              "name": "data",
              "type": "tuple",
              "components": [
                {"name": "inner", "type": "tuple", "components": [{"name": "x", "type": "uint256"}]},
                {"name": "ys", "type": "uint256[]"}
              ]
            }
          ],
          "name": "Sent",
          "type": "event"
        }
      ])

      {:ok, from_sol} = Solidity.parse_sol(sol)
      {:ok, from_json} = Solidity.parse_abi_json(abi_json)

      sol_send = Enum.find(from_sol.functions, &(&1.name == "send"))
      json_send = find_function(from_json, "send")

      assert sol_send.signature == "send(address,uint8,((uint256),uint256[]),address)"
      assert sol_send.signature == json_send.signature
      assert sol_send.selector == json_send.selector
      assert sol_send.return_type == "(bool)"
      assert sol_send.return_type == json_send.return_type
      assert sol_send.state_mutability == "payable"

      assert [%{name: "to", ty: "address"}, %{name: "kind", ty: "uint8"}, data, %{name: "token", ty: "address"}] =
               sol_send.inputs

      assert data.ty == "tuple"
      assert [%{name: "inner", ty: "tuple"}, %{name: "ys", ty: "uint256[]"}] = data.components
      assert [%{name: "x", ty: "uint256"}] = hd(data.components).components
      assert sol_send.inputs == json_send.inputs

      assert sol_send.natspec.notice == "Send value"
      assert sol_send.natspec.params["to"] == "Recipient"
      assert sol_send.natspec.params["kind"] == "Token kind"
      assert sol_send.natspec.returns["ok"] == "Success"

      [sol_event] = from_sol.events
      [json_event] = from_json.events
      assert sol_event.signature == "Sent(address,uint8,((uint256),uint256[]))"
      assert sol_event.signature == json_event.signature
      assert sol_event.topic == json_event.topic
      assert String.length(sol_event.topic) == 66
      assert sol_event.inputs == json_event.inputs
    end
  end

  describe "regression: same-named structs in different interfaces" do
    test "structs with same short name in different interfaces get distinct canonical names" do
      sol = """
      pragma solidity ^0.8.0;
      interface IA {
          struct Data { uint256 x; }
          function getA() external view returns (Data memory);
      }
      interface IB {
          struct Data { address y; }
          function getB() external view returns (Data memory);
      }
      """

      assert {:ok, result} = Solidity.parse_sol(sol)

      struct_names = result.structs |> Enum.map(& &1.name) |> Enum.sort()
      assert struct_names == ["IA.Data", "IB.Data"]

      ia_data = Enum.find(result.structs, &(&1.name == "IA.Data"))
      ib_data = Enum.find(result.structs, &(&1.name == "IB.Data"))

      assert [%{name: "x", ty: "uint256"}] = ia_data.fields
      assert [%{name: "y", ty: "address"}] = ib_data.fields
    end

    test "reports when the requested root contract is absent" do
      sol = """
      pragma solidity ^0.8.0;
      interface IA {
          function getA() external view returns (uint256);
      }
      """

      assert {:error, {:parse_error, reason}} = Solidity.__parse_sol_root__(sol, "Missing")
      assert reason == "root contract `Missing` not found"
    end

    test "root contract resolves types from its own scope correctly" do
      sol = """
      pragma solidity ^0.8.0;
      interface IA {
          struct Data { uint256 x; }
          function getA() external view returns (Data memory);
      }
      interface IB {
          struct Data { address y; }
          function getB() external view returns (Data memory);
      }
      """

      # Use the root-contract NIF to parse each interface independently
      {:ok, result_a} = Solidity.__parse_sol_root__(sol, "IA")
      {:ok, result_b} = Solidity.__parse_sol_root__(sol, "IB")

      assert Enum.map(result_a.functions, & &1.name) == ["getA"]
      assert Enum.map(result_b.functions, & &1.name) == ["getB"]

      get_a = Enum.find(result_a.functions, &(&1.name == "getA"))
      get_b = Enum.find(result_b.functions, &(&1.name == "getB"))

      # IA.Data has uint256 → return type should be ((uint256))
      assert get_a.return_type == "((uint256))"

      # IB.Data has address → return type should be ((address))
      assert get_b.return_type == "((address))"
    end
  end

  describe "parse_sol/1 modern Solidity syntax" do
    test "parses the four post-0.8.22 forms that solc 0.8.36 accepts" do
      cases = [
        {"transient state variable", "pragma solidity ^0.8.28;\ncontract C { uint256 transient lock; }\n"},
        {"literal custom storage layout", "pragma solidity ^0.8.29;\ncontract C layout at 42 { uint256 value; }\n"},
        {"constant custom storage layout",
         "pragma solidity ^0.8.31;\nuint256 constant BASE = 42;\ncontract C layout at BASE { uint256 value; }\n"},
        {"erc7201 custom storage layout",
         "pragma solidity ^0.8.35;\ncontract C layout at erc7201(\"example.storage.C\") { uint256 value; }\n"}
      ]

      for {name, source} <- cases do
        assert {:ok, result} = Solidity.parse_sol(source), "#{name} failed to parse"
        assert is_list(result.functions)
        assert result.constructor == nil
      end
    end

    test "retains file-level constants used by custom storage layout" do
      sol = """
      pragma solidity ^0.8.31;
      uint256 constant BASE = 42;
      contract C layout at BASE { uint256 value; }
      """

      assert {:ok, result} = Solidity.parse_sol(sol)
      assert [%{name: "BASE", ty: "uint256", value: "42"}] = result.constants
    end

    test "preserves source order, constructor shape, constants, and mutability strings" do
      sol = """
      pragma solidity ^0.8.31;
      contract C {
          uint256 constant LIMIT = 42;
          constructor(address payable admin) payable {}
          function second() external pure returns (uint256);
          function first() external view returns (uint256);
      }
      """

      assert {:ok, result} = Solidity.parse_sol(sol)
      assert Enum.map(result.functions, & &1.name) == ["second", "first"]
      assert Enum.map(result.functions, & &1.state_mutability) == ["pure", "view"]
      assert [%{name: "LIMIT", ty: "uint256", value: "42"}] = result.constants

      assert %{state_mutability: "payable", inputs: [admin]} = result.constructor
      assert %{name: "admin", ty: "address", components: []} = admin
    end
  end

  describe "__extract_sol_imports__/1" do
    test "returns import paths in source order without quotes" do
      sol = """
      pragma solidity ^0.8.0;
      import "./Dep.sol";
      import {Foo as Bar} from "./Lib.sol";
      import * as Token from "@oz/Token.sol";
      interface IRoot { function foo() external view returns (uint256); }
      """

      assert {:ok, imports} = Solidity.__extract_sol_imports__(sol)
      assert imports == ["./Dep.sol", "./Lib.sol", "@oz/Token.sol"]
    end

    test "returns an empty list when the source has no imports" do
      sol = """
      pragma solidity ^0.8.0;
      interface IEmpty {}
      """

      assert {:ok, []} = Solidity.__extract_sol_imports__(sol)
    end

    test "returns parse_error for invalid Solidity" do
      assert {:error, {:parse_error, reason}} = Solidity.__extract_sol_imports__("not solidity {{{")
      assert is_binary(reason)
      assert reason != ""
    end
  end

  describe "resolve_sol_file/2 graph resolution (unit, temp fixtures)" do
    @describetag :tmp_dir

    test "resolves relative imports and merges sources", %{tmp_dir: dir} do
      File.write!(Path.join(dir, "Dep.sol"), """
      pragma solidity ^0.8.0;
      interface IDep { function bar() external view returns (uint256); }
      """)

      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      import "./Dep.sol";
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:ok, resolution} = Solidity.resolve_sol_file(root)
      assert resolution.root_contract == "Root"
      assert match?([_, _], resolution.files)
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "Dep.sol"))
      assert String.contains?(resolution.source, "interface IRoot")
      assert String.contains?(resolution.source, "interface IDep")
    end

    test "resolves an absolute import path", %{tmp_dir: dir} do
      dep = Path.join(dir, "Dep.sol")

      File.write!(dep, """
      pragma solidity ^0.8.0;
      interface IDep { function bar() external view returns (uint256); }
      """)

      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      import "#{dep}";
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:ok, resolution} = Solidity.resolve_sol_file(root)
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "Dep.sol"))
    end

    test "resolves imports through an explicit remapping", %{tmp_dir: dir} do
      lib = Path.join(dir, "lib")
      File.mkdir_p!(lib)

      File.write!(Path.join(lib, "Token.sol"), """
      pragma solidity ^0.8.0;
      interface IToken { function totalSupply() external view returns (uint256); }
      """)

      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      import "@oz/Token.sol";
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:ok, resolution} = Solidity.resolve_sol_file(root, remappings: ["@oz/=lib/"])
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "lib/Token.sol"))
    end

    test "reads remappings.txt (comments/blank lines) for import resolution", %{tmp_dir: dir} do
      vendor = Path.join(dir, "vendor")
      File.mkdir_p!(vendor)

      File.write!(Path.join(vendor, "Token.sol"), """
      pragma solidity ^0.8.0;
      interface IToken { function totalSupply() external view returns (uint256); }
      """)

      File.write!(Path.join(dir, "remappings.txt"), "# a comment\n   \n@oz/=vendor/\n")

      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      import "@oz/Token.sol";
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:ok, resolution} = Solidity.resolve_sol_file(root)
      assert Enum.any?(resolution.files, &String.ends_with?(&1, "vendor/Token.sol"))
    end

    test "honors a :root_contract override", %{tmp_dir: dir} do
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:ok, resolution} = Solidity.resolve_sol_file(root, root_contract: "Custom")
      assert resolution.root_contract == "Custom"
    end

    test "rejects a blank :root_contract override", %{tmp_dir: dir} do
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:error, {:file_error, reason}} =
               Solidity.resolve_sol_file(root, root_contract: "   ")

      assert reason =~ "root contract could not be inferred"
    end

    test "rejects a non-regular root path" do
      assert {:error, {:file_error, reason}} = Solidity.resolve_sol_file(System.tmp_dir!())
      assert reason =~ "not a regular file"
    end

    test "reports an unresolved import with no matching remapping", %{tmp_dir: dir} do
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      import "@missing/Token.sol";
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:error, {:file_error, reason}} = Solidity.resolve_sol_file(root)
      assert reason =~ "could not resolve import"
    end

    test "reports an import that resolves to a non-regular file", %{tmp_dir: dir} do
      # A directory named like a .sol file → resolves but is not a regular file.
      File.mkdir_p!(Path.join(dir, "Dep.sol"))
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      import "./Dep.sol";
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:error, {:file_error, reason}} = Solidity.resolve_sol_file(root)
      assert reason =~ "did not resolve to a regular file"
    end

    test "rejects an explicit remapping with no '=' delimiter", %{tmp_dir: dir} do
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:error, {:file_error, reason}} =
               Solidity.resolve_sol_file(root, remappings: ["no-equals-sign"])

      assert reason =~ "explicit remapping #1 is invalid"
    end

    test "rejects an explicit remapping with an empty prefix", %{tmp_dir: dir} do
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:error, {:file_error, reason}} =
               Solidity.resolve_sol_file(root, remappings: ["=lib/"])

      assert reason =~ "invalid"
    end

    test "reports an invalid line in remappings.txt", %{tmp_dir: dir} do
      File.write!(Path.join(dir, "remappings.txt"), "this-line-has-no-equals\n")
      root = Path.join(dir, "Root.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      interface IRoot { function foo() external view returns (uint256); }
      """)

      assert {:error, {:file_error, reason}} = Solidity.resolve_sol_file(root)
      assert reason =~ "invalid remapping on line"
    end
  end

  describe "parse_sol/1 resource bounds and error rendering" do
    # Regression pins for two defects that the solar-parse migration (Task 61)
    # resolved as a side effect. Measured 2026-08-22: under solang-parser a
    # deeply nested expression aborted the whole BEAM with SIGBUS at ~10k levels
    # (~20 KB of source — well inside an ordinary contract), and parse errors
    # crossed the NIF boundary as `format!("{:?}", ..)` dumps of internal parser
    # types. Both are pinned here so a future parser swap cannot reintroduce
    # them silently.
    setup do
      nested = fn depth ->
        "contract A { function f() public pure returns (uint) { return " <>
          String.duplicate("(", depth) <> "1" <> String.duplicate(")", depth) <> "; } }"
      end

      {:ok, nested: nested}
    end

    test "all source entrypoints reject inputs larger than one MiB" do
      source = String.duplicate(" ", 1_048_577) <> "contract C {}"

      for result <- [
            Solidity.parse_sol(source),
            Solidity.__parse_sol_root__(source, "C"),
            Solidity.__extract_sol_imports__(source)
          ] do
        assert {:error, {:parse_error, message}} = result
        assert message =~ "1048576 bytes"
      end
    end

    test "rejects nested Yul calls and function types before recursive parsing" do
      yul = String.duplicate("add(1,", 600) <> "1" <> String.duplicate(")", 600)
      type = String.duplicate("function(", 255) <> "uint" <> String.duplicate(")", 255)

      for body <- ["function f() external { assembly { let x := #{yul} } }", "#{type} x;"] do
        assert {:error, {:parse_error, message}} = Solidity.parse_sol("contract C { #{body} }")
        assert message =~ "delimiter nesting limit exceeded"
      end
    end

    test "rejects deeply nested types, member access and exponentiation" do
      closing = String.duplicate(")", 4096)

      for declaration <- [
            String.duplicate("mapping(uint => ", 4096) <> "uint" <> closing <> " x;",
            String.duplicate("function(", 4096) <> "uint" <> closing <> " x;",
            "uint" <> String.duplicate("[]", 4096) <> " x;",
            "uint constant X = a" <> String.duplicate(".b", 4096) <> ";",
            "uint constant X = " <> String.duplicate("2 ** ", 4096) <> "1;"
          ] do
        assert {:error, {:parse_error, _}} = Solidity.parse_sol("contract C { #{declaration} }")
      end
    end

    test "rejects malformed binary literals and preserves fractional literals" do
      assert {:error, {:parse_error, _}} = Solidity.parse_sol("uint constant X = 0b2;")

      assert {:ok, %{constants: [%{value: "1.25"}]}} =
               Solidity.parse_sol("uint constant X = 1.25;")
    end

    test "deeply nested expressions return a tagged error instead of killing the VM",
         %{nested: nested} do
      for depth <- [1_000, 10_000, 50_000] do
        assert {:error, {:parse_error, message}} = Solidity.parse_sol(nested.(depth)),
               "depth #{depth} must be rejected, not parsed or fatal"

        assert is_binary(message)
      end

      # The calling process is the real assertion: a stack overflow in the NIF
      # takes the emulator down, so reaching this line at all is the guarantee.
      assert Process.alive?(self())
    end

    test "a rejected source still leaves the parser usable", %{nested: nested} do
      assert {:error, {:parse_error, _}} = Solidity.parse_sol(nested.(50_000))
      assert {:ok, %{functions: [_ | _]}} = Solidity.parse_sol("contract A { function f() public {} }")
    end

    test "syntax errors carry position and expectation, not a Rust Debug dump" do
      assert {:error, {:parse_error, message}} =
               Solidity.parse_sol("contract A { function f() public { let x = ; } }")

      assert message =~ "expected"
      assert message =~ "1:36", "the message must locate the failure"

      refute message =~ ~r/\bDiagnostic\s*\{/,
             "internal parser types must not be rendered into the message"

      refute message =~ ~r/\bloc:\s*File\(/,
             "internal parser types must not be rendered into the message"
    end
  end

  describe "parse_sol_file/2 single-file fallback (unit, temp fixtures)" do
    @describetag :tmp_dir

    test "falls back to whole-source parse when the root-contract name mismatches the filename",
         %{tmp_dir: dir} do
      # File basename "Mismatch" but the only contract is "IActual"; single file, no imports.
      root = Path.join(dir, "Mismatch.sol")

      File.write!(root, """
      pragma solidity ^0.8.0;
      interface IActual { function foo() external view returns (uint256); }
      """)

      assert {:ok, result} = Solidity.parse_sol_file(root)
      assert Enum.any?(result.functions, &(&1.name == "foo"))
    end
  end

  # --- Helpers ---

  @doc false
  # Finds a function by name in the parsed ABI, raises if not found
  defp find_function(abi, name) do
    Enum.find(abi.functions, fn f -> f.name == name end) ||
      raise "Function #{name} not found in ABI"
  end

  @doc false
  defp dummy_args(inputs), do: Enum.map(inputs, &dummy_value/1)

  @doc false
  defp dummy_value(%{ty: "address"}), do: <<0::160>>
  defp dummy_value(%{ty: "bool"}), do: false
  defp dummy_value(%{ty: "string"}), do: ""
  defp dummy_value(%{ty: "bytes"}), do: ""
  defp dummy_value(%{ty: "tuple", components: comps}), do: List.to_tuple(dummy_args(comps))
  defp dummy_value(%{ty: "uint" <> _}), do: 0
  defp dummy_value(%{ty: "int" <> _}), do: 0
  defp dummy_value(%{ty: "bytes" <> _}), do: <<0::256>>
  defp dummy_value(_), do: 0
end
