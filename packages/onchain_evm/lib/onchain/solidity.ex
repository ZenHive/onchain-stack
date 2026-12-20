defmodule Onchain.Solidity do
  @moduledoc """
  Solidity parsing and native compilation via Rustler.

  Use Solar 0.3.x through `compile/2` or `compile!/2` for Sleuth queries,
  code generation, local simulation and tests. Canonical `solc` or Foundry
  remains the reference for verified mainnet deployments. Solar can emit
  different bytecode for the same source.

  Parsing supports three input modes:

  - **ABI JSON** — standard `solc` output. Parses function signatures, selectors,
    parameter types, events, and errors. Use `parse_abi_json/1`.
  - **Solidity source** — raw source strings via `solar-parse`. Recovers
    structs, enums, NatSpec, and constants that ABI JSON discards, and accepts
    Solidity through 0.8.36 (`transient` storage, custom storage layouts). Use
    `parse_sol/1`.
  - **Resolved Solidity files** — root `.sol` files with relative imports and
    Foundry-style remappings. Use `resolve_sol_file/2` or `parse_sol_file/2`.

  ## Output Structure

  Both parsers return maps with `:functions`, `:events`, `:errors`, `:constructor`.
  The Solidity parser additionally returns `:structs`, `:enums`, and `:constants`,
  and attaches `:natspec` to each function entry.

  ### Parameter Maps

  All parameter maps use `:ty` (not `:type`) for the Solidity type string. Nested
  struct/tuple parameters include `:components` with recursive `param()` maps.

  ### Selectors & Topics

  Selectors and topic hashes are `0x`-prefixed hex strings (e.g. `"0x70a08231"`),
  consistent with the `Onchain.Hex` convention used throughout the codebase.

  The `:return_type` field on each function produces tuple-type strings compatible
  with `Onchain.ABI.decode_response/2` (e.g. `"(uint256,uint256,bool)"`).

  ## Error Format

  | Source | Error Shape |
  |--------|-------------|
  | Invalid JSON / malformed ABI | `{:error, {:parse_error, reason}}` |
  | Compilation failure | `{:error, {:compile_error, diagnostics_or_reason}}` |
  | Invalid Solidity source | `{:error, {:parse_error, reason}}` |
  | File not found / unreadable | `{:error, {:file_error, reason}}` |

  ## Functions

  | Function | Purpose |
  |----------|---------|
  | `compile/2` | Compile a self-contained contract to ABI and bytecode |
  | `compile!/2` | Same, raises on error |
  | `parse_abi_json/1` | Parse ABI JSON string → structured map |
  | `parse_abi_json!/1` | Same, raises on error |
  | `parse_abi_file/1` | Read file + parse ABI JSON |
  | `parse_abi_file!/1` | Same, raises on error |
  | `parse_sol/1` | Parse Solidity source string → enriched map |
  | `parse_sol!/1` | Same, raises on error |
  | `resolve_sol_file/2` | Resolve a root `.sol` file, its imports, and remappings |
  | `resolve_sol_file!/2` | Same, raises on error |
  | `parse_sol_file/2` | Resolve imports/remappings, then parse the root contract |
  | `parse_sol_file!/2` | Same, raises on error |
  """

  use Descripex, namespace: "/solidity"
  use RustlerPrecompiled, Onchain.Precompiled.opts("onchain_solidity")

  import Onchain.BangHelper, only: [defbang: 2]

  alias Onchain.Contract.Generator.ResolvedInput
  alias Onchain.Solidity.Resolver

  # --- Types ---

  @typedoc "ABI parameter with Solidity type and optional nested components."
  @type param :: %{name: String.t(), ty: String.t(), components: [param()]}

  @typedoc "Event parameter — like `param()` but includes `:indexed` flag."
  @type event_param :: %{
          name: String.t(),
          ty: String.t(),
          indexed: boolean(),
          components: [param()]
        }

  @typedoc "Parsed ABI function entry."
  @type function_info :: %{
          name: String.t(),
          signature: String.t(),
          selector: String.t(),
          return_type: String.t(),
          state_mutability: String.t(),
          inputs: [param()],
          outputs: [param()]
        }

  @typedoc "Parsed function entry with NatSpec (from .sol source)."
  @type function_info_with_natspec :: %{
          name: String.t(),
          signature: String.t(),
          selector: String.t(),
          return_type: String.t(),
          state_mutability: String.t(),
          inputs: [param()],
          outputs: [param()],
          natspec: natspec() | nil
        }

  @typedoc "Parsed ABI event entry."
  @type event_info :: %{
          name: String.t(),
          signature: String.t(),
          topic: String.t(),
          anonymous: boolean(),
          inputs: [event_param()]
        }

  @typedoc "Parsed ABI error entry."
  @type error_info :: %{
          name: String.t(),
          signature: String.t(),
          selector: String.t(),
          inputs: [param()]
        }

  @typedoc "Parsed ABI constructor entry, or `nil` if not present."
  @type constructor_info :: %{inputs: [param()], state_mutability: String.t()} | nil

  @typedoc "Complete parsed ABI with functions, events, errors, and constructor."
  @type parsed_abi :: %{
          functions: [function_info()],
          events: [event_info()],
          errors: [error_info()],
          constructor: constructor_info()
        }

  @typedoc "Struct definition from Solidity source."
  @type struct_info :: %{name: String.t(), fields: [%{name: String.t(), ty: String.t()}]}

  @typedoc "Enum definition from Solidity source."
  @type enum_info :: %{name: String.t(), variants: [String.t()]}

  @typedoc "Constant definition from Solidity source."
  @type constant_info :: %{name: String.t(), ty: String.t(), value: String.t()}

  @typedoc "NatSpec documentation for a function."
  @type natspec :: %{
          notice: String.t(),
          params: %{String.t() => String.t()},
          returns: %{String.t() => String.t()}
        }

  @typedoc "Complete parsed Solidity source with structs, enums, constants, and NatSpec."
  @type parsed_sol :: %{
          functions: [function_info_with_natspec()],
          events: [event_info()],
          errors: [error_info()],
          constructor: constructor_info(),
          structs: [struct_info()],
          enums: [enum_info()],
          constants: [constant_info()]
        }

  @typedoc "Foundry-style remapping string such as `\"@aave/core-v3/=lib/aave-v3-core/\"`."
  @type remapping_string :: String.t()

  @typedoc "Options for resolved Solidity file parsing."
  @type parse_sol_file_opts :: [remappings: [remapping_string()], root_contract: String.t()]

  @typedoc "Resolved Solidity file graph and merged source."
  @type resolved_sol_file :: %{
          source: String.t(),
          files: [String.t()],
          root_contract: String.t()
        }

  @typedoc "Solar output with string-keyed ABI entries and Standard JSON diagnostics."
  @type compiled :: %{
          abi: [map()],
          bytecode: String.t(),
          runtime_bytecode: String.t(),
          warnings: [map()],
          compiler_version: String.t(),
          evm_version: String.t(),
          optimizer: :none | :gas | :size,
          optimizer_runs: non_neg_integer() | nil
        }

  api(:compile, "Compile Solidity source with the linked Solar compiler.",
    params: [
      source: [kind: :value, description: "Self-contained Solidity source, up to 1 MiB"],
      opts: [kind: :value, description: "Optional :root_contract, :evm_version, :optimizer and :optimizer_runs"]
    ],
    returns: %{
      type: "{:ok, compiled()} | {:error, {:compile_error, term()}}",
      description: "ABI, bytecodes, warnings and compiler settings"
    }
  )

  @doc """
  Compiles one deployable contract. Specify `:root_contract` by name when
  the source defines several. Imports are disabled.

  Pass an EVM fork string as `:evm_version`, an `:optimizer` mode of
  `:none`, `:gas` or `:size`, and optionally an unsigned 64-bit
  `:optimizer_runs` count. Omitted settings use Solar's defaults.
  The result reports the linked compiler version and selected settings.

  `:bytecode` is creation code without constructor arguments. Append the
  ABI-encoded arguments before passing it to Sleuth. `:runtime_bytecode`
  is the runtime template before constructor patching of immutable values.
  Both are 0x-prefixed hex. Solar diagnostics use Standard JSON keys,
  including `"severity"`, `"message"` and, when available, `"sourceLocation"`.
  """
  @spec compile(String.t(), keyword()) :: {:ok, compiled()} | {:error, {:compile_error, [map()] | String.t()}}
  def compile(source, opts \\ []) when is_binary(source) and is_list(opts) do
    with {:ok, settings} <- Keyword.validate(opts, [:root_contract, :evm_version, :optimizer, :optimizer_runs]),
         mode when mode in [nil, :none, :gas, :size] <- settings[:optimizer],
         runs when is_nil(runs) or runs in 0..0xFFFFFFFFFFFFFFFF <- settings[:optimizer_runs],
         evm when is_nil(evm) or is_binary(evm) <- settings[:evm_version],
         root when is_nil(root) or is_binary(root) <- settings[:root_contract] do
      case compile_native(source, root, evm, mode && Atom.to_string(mode), runs) do
        {:ok, json} -> decode_compilation(JSON.decode!(json))
        {:error, reason} -> {:error, {:compile_error, reason}}
      end
    else
      _ -> {:error, {:compile_error, "Invalid Solar compiler options"}}
    end
  end

  api(:compile!, "Compile Solidity source or raise on failure.",
    params: [
      source: [kind: :value, description: "Self-contained Solidity source, up to 1 MiB"],
      opts: [kind: :value, description: "Optional :root_contract, :evm_version, :optimizer and :optimizer_runs"]
    ],
    returns: %{type: "compiled()", description: "ABI, bytecodes, warnings and compiler settings"}
  )

  @spec compile!(String.t(), keyword()) :: compiled()
  defbang(compile!(source, opts \\ []), fallback: "Solidity compilation failed")

  defp compile_native(_source, _root, _evm, _optimizer, _runs), do: :erlang.nif_error(:nif_not_loaded)

  defp decode_compilation(%{"errors" => errors}), do: {:error, {:compile_error, errors}}

  defp decode_compilation(result) do
    {:ok,
     %{
       abi: result["abi"],
       bytecode: result["bytecode"],
       runtime_bytecode: result["runtime_bytecode"],
       warnings: result["warnings"],
       compiler_version: result["compiler_version"],
       evm_version: result["evm_version"],
       optimizer: String.to_existing_atom(result["optimizer"]),
       optimizer_runs: result["optimizer_runs"]
     }}
  end

  # --- parse_abi_json ---

  api(:parse_abi_json, "Parse a Solidity ABI JSON string into structured Elixir data.",
    params: [
      json: [
        kind: :value,
        description: "ABI JSON string (standard solc output format — array of ABI items)"
      ]
    ],
    returns: %{
      type: "{:ok, parsed_abi()} | {:error, {:parse_error, String.t()}}",
      description: "Parsed ABI with :functions, :events, :errors, :constructor keys"
    }
  )

  @spec parse_abi_json(String.t()) :: {:ok, parsed_abi()} | {:error, {:parse_error, String.t()}}
  defdelegate parse_abi_json(json), to: Onchain.Contract.ABI

  # --- parse_abi_json! ---

  api(:parse_abi_json!, "Parse a Solidity ABI JSON string. Raises on error.",
    params: [
      json: [
        kind: :value,
        description: "ABI JSON string (standard solc output format — array of ABI items)"
      ]
    ],
    returns: %{
      type: "parsed_abi()",
      description: "Parsed ABI with :functions, :events, :errors, :constructor keys"
    }
  )

  @spec parse_abi_json!(String.t()) :: parsed_abi()
  # defbang expands to the same case/raise pattern, see Onchain.BangHelper
  defbang(parse_abi_json!(json),
    errors: [parse_error: "ABI parse failed"],
    fallback: "ABI parse failed"
  )

  # --- parse_abi_file ---

  api(:parse_abi_file, "Read a file and parse its contents as Solidity ABI JSON.",
    params: [
      path: [
        kind: :value,
        description: "Path to an ABI JSON file (e.g. \"priv/abis/erc20.json\")"
      ]
    ],
    returns: %{
      type: "{:ok, parsed_abi()} | {:error, {:parse_error, String.t()} | {:file_error, String.t()}}",
      description: "Parsed ABI with :functions, :events, :errors, :constructor keys"
    }
  )

  @spec parse_abi_file(String.t()) ::
          {:ok, parsed_abi()} | {:error, {:parse_error, String.t()} | {:file_error, String.t()}}
  def parse_abi_file(path) do
    case File.read(path) do
      {:ok, contents} -> parse_abi_json(contents)
      {:error, reason} -> {:error, {:file_error, "#{path}: #{reason}"}}
    end
  end

  # --- parse_abi_file! ---

  api(:parse_abi_file!, "Read a file and parse its contents as Solidity ABI JSON. Raises on error.",
    params: [
      path: [
        kind: :value,
        description: "Path to an ABI JSON file (e.g. \"priv/abis/erc20.json\")"
      ]
    ],
    returns: %{
      type: "parsed_abi()",
      description: "Parsed ABI with :functions, :events, :errors, :constructor keys"
    }
  )

  @spec parse_abi_file!(String.t()) :: parsed_abi()
  # defbang expands to the same case/raise pattern, see Onchain.BangHelper
  defbang(parse_abi_file!(path),
    errors: [parse_error: "ABI parse failed", file_error: "ABI file error"],
    fallback: "ABI error"
  )

  # --- parse_sol ---

  api(
    :parse_sol,
    "Parse a Solidity source string into structured Elixir data with structs, enums, and NatSpec.",
    params: [
      source: [
        kind: :value,
        description: "Solidity source code string (e.g. an interface definition)"
      ]
    ],
    returns: %{
      type: "{:ok, parsed_sol()} | {:error, {:parse_error, String.t()}}",
      description:
        "Enriched parsed data with :functions, :events, :errors, :constructor, :structs, :enums, :constants keys"
    }
  )

  @spec parse_sol(String.t()) :: {:ok, parsed_sol()} | {:error, {:parse_error, String.t()}}
  def parse_sol(_source), do: :erlang.nif_error(:nif_not_loaded)

  # --- parse_sol! ---

  api(:parse_sol!, "Parse a Solidity source string. Raises on error.",
    params: [
      source: [
        kind: :value,
        description: "Solidity source code string (e.g. an interface definition)"
      ]
    ],
    returns: %{
      type: "parsed_sol()",
      description:
        "Enriched parsed data with :functions, :events, :errors, :constructor, :structs, :enums, :constants keys"
    }
  )

  @spec parse_sol!(String.t()) :: parsed_sol()
  # defbang expands to the same case/raise pattern, see Onchain.BangHelper
  defbang(parse_sol!(source),
    errors: [parse_error: "Solidity parse failed"],
    fallback: "Solidity parse failed"
  )

  # --- resolve_sol_file ---

  api(:resolve_sol_file, "Resolve a root Solidity file, its imports, and remappings.",
    params: [
      path: [
        kind: :value,
        description: "Path to the root .sol file"
      ],
      opts: [
        kind: :value,
        description:
          "Keyword opts. Supports :root_contract override and :remappings with Foundry-style `prefix=target` entries"
      ]
    ],
    returns: %{
      type: "{:ok, resolved_sol_file()} | {:error, {:file_error, String.t()} | {:parse_error, String.t()}}",
      description: "Merged source, resolved file list, and selected root contract"
    }
  )

  @spec resolve_sol_file(String.t(), parse_sol_file_opts()) ::
          {:ok, resolved_sol_file()} | {:error, {:file_error, String.t()} | {:parse_error, String.t()}}
  def resolve_sol_file(path, opts \\ []), do: Resolver.resolve_sol_file(path, opts)

  # --- resolve_sol_file! ---

  api(:resolve_sol_file!, "Resolve a root Solidity file. Raises on error.",
    params: [
      path: [
        kind: :value,
        description: "Path to the root .sol file"
      ],
      opts: [
        kind: :value,
        description:
          "Keyword opts. Supports :root_contract override and :remappings with Foundry-style `prefix=target` entries"
      ]
    ],
    returns: %{
      type: "resolved_sol_file()",
      description: "Merged source, resolved file list, and selected root contract"
    }
  )

  @spec resolve_sol_file!(String.t(), parse_sol_file_opts()) :: resolved_sol_file()
  # defbang expands to the same case/raise pattern, see Onchain.BangHelper
  defbang(resolve_sol_file!(path, opts \\ []),
    errors: [parse_error: "Solidity parse failed", file_error: "Solidity file error"],
    fallback: "Solidity error"
  )

  # --- parse_sol_file ---

  api(:parse_sol_file, "Resolve a Solidity file graph and parse the selected root contract.",
    params: [
      path: [
        kind: :value,
        description: "Path to a root .sol file (e.g. \"priv/contracts/IPool.sol\")"
      ],
      opts: [
        kind: :value,
        description:
          "Keyword opts. Supports :root_contract override and :remappings with Foundry-style `prefix=target` entries"
      ]
    ],
    returns: %{
      type: "{:ok, parsed_sol()} | {:error, {:parse_error, String.t()} | {:file_error, String.t()}}",
      description:
        "Enriched parsed data with :functions, :events, :errors, :constructor, :structs, :enums, :constants keys"
    }
  )

  @spec parse_sol_file(String.t(), parse_sol_file_opts()) ::
          {:ok, parsed_sol()} | {:error, {:parse_error, String.t()} | {:file_error, String.t()}}
  def parse_sol_file(path, opts \\ []), do: Resolver.parse_sol_file(path, opts)

  # --- parse_sol_file! ---

  api(:parse_sol_file!, "Resolve a Solidity file graph and parse it. Raises on error.",
    params: [
      path: [
        kind: :value,
        description: "Path to a root .sol file (e.g. \"priv/contracts/IPool.sol\")"
      ],
      opts: [
        kind: :value,
        description:
          "Keyword opts. Supports :root_contract override and :remappings with Foundry-style `prefix=target` entries"
      ]
    ],
    returns: %{
      type: "parsed_sol()",
      description:
        "Enriched parsed data with :functions, :events, :errors, :constructor, :structs, :enums, :constants keys"
    }
  )

  @spec parse_sol_file!(String.t(), parse_sol_file_opts()) :: parsed_sol()
  # defbang expands to the same case/raise pattern, see Onchain.BangHelper
  defbang(parse_sol_file!(path, opts \\ []),
    errors: [parse_error: "Solidity parse failed", file_error: "Solidity file error"],
    fallback: "Solidity error"
  )

  @doc false
  @spec __parse_sol_root__(String.t(), String.t()) ::
          {:ok, parsed_sol()} | {:error, {:parse_error, String.t()}}
  def __parse_sol_root__(_source, _root_contract), do: :erlang.nif_error(:nif_not_loaded)

  @doc false
  @spec __extract_sol_imports__(String.t()) ::
          {:ok, [String.t()]} | {:error, {:parse_error, String.t()}}
  def __extract_sol_imports__(_source), do: :erlang.nif_error(:nif_not_loaded)

  @doc false
  @spec resolve_generator_input(keyword(), Macro.Env.t() | nil) :: ResolvedInput.t()
  def resolve_generator_input(opts, env) do
    if sol = Keyword.get(opts, :sol) do
      %ResolvedInput{abi: parse_sol!(sol), is_sol: true, external_files: []}
    else
      resolve_sol_file_input(Keyword.fetch!(opts, :sol_file), opts, env)
    end
  end

  @doc false
  # Resolves a root Solidity file relative to the caller module and parses the selected contract.
  @spec resolve_sol_file_input(String.t(), keyword(), Macro.Env.t() | nil) :: ResolvedInput.t()
  defp resolve_sol_file_input(file, opts, env) do
    sol_path = expand_sol_file_path(file, env)
    sol_opts = Keyword.take(opts, [:remappings, :root_contract])
    resolution = Onchain.Solidity.resolve_sol_file!(sol_path, sol_opts)

    abi =
      case Onchain.Solidity.__parse_sol_root__(resolution.source, resolution.root_contract) do
        {:ok, parsed} -> parsed
        {:error, {:parse_error, reason}} -> raise "Solidity parse failed: #{reason}"
        {:error, reason} -> raise "Solidity parse failed: #{inspect(reason)}"
      end

    %ResolvedInput{abi: abi, is_sol: true, external_files: resolution.files}
  end

  @doc false
  # Expands sol_file paths relative to the caller file when available.
  @spec expand_sol_file_path(String.t(), Macro.Env.t() | nil) :: String.t()
  defp expand_sol_file_path(file, nil), do: Path.expand(file)

  defp expand_sol_file_path(file, env) do
    Path.expand(file, Path.dirname(env.file))
  end
end
