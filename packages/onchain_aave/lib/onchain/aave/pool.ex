defmodule Onchain.Aave.Pool do
  @moduledoc """
  High-level Aave V3 Pool read and write operations.

  Direct reads, the Multicall3 envelope and successful sub-calls all use
  `strict: true`. Pinned V3 and V4 reads at Ethereum block
  25_800_000 passed these checks. Strict decoding rejects invalid `bool` values,
  dirty `uint`/`int` padding, trailing bytes and out-of-bounds lengths.
  It leaves `address` padding and `bytesN`/`string` right padding unchecked.

  **Read operations** compose `Address`, `Contracts`, `ABI`, `RPC`, and `Math`
  into single-call functions that return converted `Decimal` values.

  **Calldata builders** (`build_supply/4`, `build_withdraw/4`, `build_borrow/4`,
  `build_repay/4`) return the Pool address, hex calldata and zero ETH value
  without RPC or signing. Supply and borrow use referral code zero.

  **Write operations** build the call and delegate to
  `Signer.send_transaction/3`. Gas limits are NOT defaulted per operation —
  Aave ops typically need more than Signer's default 100k (supply ~200k,
  borrow ~300k). Specify via `:gas_limit` in opts.

  ## Error Format

  Errors pass through from the underlying module that failed:

  | Source | Error Shape |
  |--------|-------------|
  | `Onchain.Address.validate/1` | `{:error, {:invalid_address, input}}` |
  | `Onchain.Aave.Contracts.address/2` | `{:error, {:unsupported_network, network}}` |
  | `Onchain.ABI.encode_hex_call/2` | `{:error, {:encode_error, reason}}` |
  | `Onchain.RPC.eth_call/3` | `{:error, {:rpc_error, map}}` |
  | `Onchain.ABI.decode_response/3` | `{:error, {:decode_error, reason}}` |
  | `Onchain.Signer.send_transaction/3` | `{:error, {:missing_option, ...}}`, `{:error, {:sign_error, ...}}`, etc. |
  | Interest rate mode validation | `{:error, {:invalid_interest_rate_mode, value}}`, `{:error, {:unsupported_interest_rate_mode, :stable}}` |

  ## Functions

  | Function | Purpose |
  |----------|---------|
  | `get_user_account_data/2` | Full position summary as `UserAccountData` struct |
  | `get_user_account_data!/2` | Same, raises on error |
  | `get_user_account_data_many/2` | Batch many users' positions in one Multicall3 round-trip |
  | `get_user_account_data_many!/2` | Same, raises on error |
  | `get_reserve_variable_debt_token/2` | Variable debt-token address for a reserve via `getReserveVariableDebtToken` |
  | `get_reserve_variable_debt_token!/2` | Same, raises on error |
  | `supply/4` | Supply asset to pool (returns tx hash) |
  | `supply!/4` | Same, raises on error |
  | `withdraw/4` | Withdraw asset from pool (returns tx hash) |
  | `withdraw!/4` | Same, raises on error |
  | `borrow/4` | Borrow asset from pool (returns tx hash) |
  | `borrow!/4` | Same, raises on error |
  | `repay/4` | Repay borrowed asset (returns tx hash) |
  | `repay!/4` | Same, raises on error |
  """

  use Descripex, namespace: "/aave/pool"

  alias Onchain.Aave.Contracts
  alias Onchain.Aave.Opts
  alias Onchain.Aave.Types.UserAccountData
  alias Onchain.Address
  alias Onchain.Hex
  alias Onchain.Multicall
  # --- get_user_account_data ---
  alias Onchain.RPC
  alias Onchain.Signer

  @typep call :: %{to: String.t(), data: String.t(), value: 0}

  @referral_code 0
  @variable_rate 2

  @user_account_data_response "(uint256,uint256,uint256,uint256,uint256,uint256)"
  @variable_debt_token_response "(address)"

  api(:get_user_account_data, "Fetch a user's full Aave V3 position as converted Decimal values.",
    params: [
      user_address: [
        kind: :value,
        description: "User address as 0x hex string or 20-byte binary"
      ],
      opts: [
        kind: :value,
        default: [],
        description: "Options: :network (default :ethereum), :rpc_url, :timeout, :block"
      ]
    ],
    returns: %{
      type: "{:ok, UserAccountData.t()} | {:error, term()}",
      description:
        "UserAccountData struct with Decimal values for collateral, debt, borrows, thresholds, and health factor",
      example: ~s[%UserAccountData{total_collateral_base: Decimal.new("1234.56"), health_factor: Decimal.new("1.5"), ...}]
    }
  )

  # --- get_user_account_data! ---
  @spec get_user_account_data(String.t() | binary(), keyword()) ::
          {:ok, UserAccountData.t()} | {:error, term()}
  def get_user_account_data(user_address, opts \\ []) do
    {network_opts, rpc_opts} = Opts.split_network(opts)

    with {:ok, user_bin} <- Address.validate(user_address),
         {:ok, pool_addr} <- Contracts.address(:pool, network_opts),
         {:ok, calldata} <- Onchain.ABI.encode_hex_call("getUserAccountData(address)", [user_bin]),
         {:ok, hex_result} <- RPC.eth_call(pool_addr, calldata, rpc_opts) do
      decode_account_data(hex_result)
    end
  end

  api(:get_user_account_data!, "Fetch a user's full Aave V3 position. Raises on error.",
    params: [
      user_address: [
        kind: :value,
        description: "User address as 0x hex string or 20-byte binary"
      ],
      opts: [
        kind: :value,
        default: [],
        description: "Options: :network (default :ethereum), :rpc_url, :timeout, :block"
      ]
    ],
    returns: %{
      type: "UserAccountData.t()",
      # --- get_user_account_data_many ---
      description:
        "UserAccountData struct with Decimal values for collateral, debt, borrows, thresholds, and health factor"
    }
  )

  @spec get_user_account_data!(String.t() | binary(), keyword()) :: UserAccountData.t()
  def get_user_account_data!(user_address, opts \\ []) do
    case get_user_account_data(user_address, opts) do
      {:ok, data} -> data
      {:error, reason} -> raise "get_user_account_data failed: #{inspect(reason)}"
    end
  end

  api(
    :get_user_account_data_many,
    "Batch-fetch many users' Aave V3 positions in a single Multicall3 round-trip.",
    params: [
      user_addresses: [
        kind: :value,
        description: "List of user addresses as 0x hex strings or 20-byte binaries"
      ],
      opts: [
        kind: :value,
        default: [],
        description: "Options: :network (default :ethereum), :rpc_url, :timeout, :block"
      ]
    ],
    returns: %{
      type: "{:ok, [UserAccountData.t()]} | {:error, term()}",
      description:
        "List of UserAccountData structs aligned positionally with the input. Empty input returns {:ok, []} with no RPC call."
    }
  )

  # --- get_user_account_data_many! ---

  @spec get_user_account_data_many([String.t() | binary()], keyword()) ::
          {:ok, [UserAccountData.t()]} | {:error, term()}

  def get_user_account_data_many(user_addresses, opts \\ [])

  def get_user_account_data_many([], _opts), do: {:ok, []}

  def get_user_account_data_many(user_addresses, opts) when is_list(user_addresses) do
    {network_opts, rpc_opts} = Opts.split_network(opts)

    with {:ok, user_bins} <- Opts.validate_addresses(user_addresses),
         {:ok, pool_addr} <- Contracts.address(:pool, network_opts),
         calls = build_account_data_calls(pool_addr, user_bins),
         {:ok, results} <- Multicall.aggregate3(calls, Keyword.put(rpc_opts, :strict, true)) do
      collect_account_data(results)
    end
  end

  api(
    :get_user_account_data_many!,
    "Batch-fetch many users' Aave V3 positions in one round-trip. Raises on error.",
    params: [
      user_addresses: [
        kind: :value,
        description: "List of user addresses as 0x hex strings or 20-byte binaries"
      ],
      opts: [
        kind: :value,
        default: [],
        # --- get_reserve_variable_debt_token ---
        description: "Options: :network (default :ethereum), :rpc_url, :timeout, :block"
      ]
    ],
    returns: %{
      type: "[UserAccountData.t()]",
      description: "List of UserAccountData structs aligned positionally with the input"
    }
  )

  @spec get_user_account_data_many!([String.t() | binary()], keyword()) :: [UserAccountData.t()]
  def get_user_account_data_many!(user_addresses, opts \\ []) do
    case get_user_account_data_many(user_addresses, opts) do
      {:ok, data} -> data
      {:error, reason} -> raise "get_user_account_data_many failed: #{inspect(reason)}"
    end
  end

  api(
    :get_reserve_variable_debt_token,
    """
    Resolve a reserve's variable debt-token address via IPool.getReserveVariableDebtToken.

    Historical `:block` reads require an archive node; a pruned or plan-limited
    endpoint may return `-32001` when the requested state is unavailable.
    """,
    params: [
      asset: [kind: :value, description: "Underlying reserve asset address"],
      opts: [
        kind: :value,
        default: [],
        description: "Options: :network (default :ethereum), :rpc_url, :timeout, :block"
      ]
    ],
    returns: %{
      type: "{:ok, String.t()} | {:error, term()}",
      # --- get_reserve_variable_debt_token! ---
      description: "Checksummed variable debt-token contract address"
    }
  )

  @spec get_reserve_variable_debt_token(String.t() | binary(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def get_reserve_variable_debt_token(asset, opts \\ []) do
    {network_opts, rpc_opts} = Opts.split_network(opts)

    with {:ok, asset_bin} <- Address.validate(asset),
         {:ok, pool_addr} <- Contracts.address(:pool, network_opts),
         {:ok, calldata} <- Onchain.ABI.encode_hex_call("getReserveVariableDebtToken(address)", [asset_bin]),
         {:ok, hex} <- RPC.eth_call(pool_addr, calldata, rpc_opts),
         {:ok, [debt_token_bin]} <- Onchain.ABI.decode_response(@variable_debt_token_response, hex, strict: true) do
      Address.checksum(debt_token_bin)
    end
  end

  api(
    :get_reserve_variable_debt_token!,
    """
    Resolve a reserve's variable debt-token address. Raises on error.

    Historical `:block` reads require an archive node; a pruned or plan-limited
    endpoint may return `-32001` when the requested state is unavailable.
    """,
    params: [
      asset: [kind: :value, description: "Underlying reserve asset address"],
      opts: [
        kind: :value,
        default: [],
        description: "Options: :network (default :ethereum), :rpc_url, :timeout, :block"
      ]
    ],
    returns: %{
      type: :string,
      description: "Checksummed variable debt-token contract address"
    }
  )

  @spec get_reserve_variable_debt_token!(String.t() | binary(), keyword()) :: String.t()
  def get_reserve_variable_debt_token!(asset, opts \\ []) do
    case get_reserve_variable_debt_token(asset, opts) do
      {:ok, address} -> address
      {:error, reason} -> raise "get_reserve_variable_debt_token failed: #{inspect(reason)}"
    end
  end

  api(:build_supply, "Build a V3 Pool supply call without signing or sending.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to supply"],
      amount: [kind: :value, description: "Amount to supply (raw integer, not decimal-adjusted)"],
      on_behalf_of: [kind: :value, description: "Address that receives the aTokens"],
      opts: [kind: :value, default: [], description: ":network (default :ethereum)"]
    ],
    returns: %{type: "{:ok, map()} | {:error, term()}", description: "Pool address, hex calldata and zero ETH value"}
  )

  @spec build_supply(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, call()} | {:error, term()}
  def build_supply(asset, amount, on_behalf_of, opts \\ []) do
    with {:ok, asset_bin} <- Address.validate(asset),
         {:ok, obo_bin} <- Address.validate(on_behalf_of) do
      build_pool_call(
        opts,
        "supply(address,uint256,address,uint16)",
        [asset_bin, amount, obo_bin, @referral_code]
      )
    end
  end

  api(:supply, "Supply an asset to the Aave V3 Pool.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to supply"],
      amount: [kind: :value, description: "Amount to supply (raw integer, not decimal-adjusted)"],
      on_behalf_of: [kind: :value, description: "Address that receives the aTokens"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :gas_limit (recommend ~200k for supply)"
      ]
    ],
    returns: %{
      type: "{:ok, String.t()} | {:error, term()}",
      description: "Transaction hash hex string"
    }

    # --- supply ---
  )

  @spec supply(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def supply(asset, amount, on_behalf_of, opts) do
    send_pool_tx(build_supply(asset, amount, on_behalf_of, opts), opts)
  end

  api(:supply!, "Supply an asset to the Aave V3 Pool. Raises on error.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to supply"],
      amount: [kind: :value, description: "Amount to supply (raw integer, not decimal-adjusted)"],
      on_behalf_of: [kind: :value, description: "Address that receives the aTokens"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :gas_limit (recommend ~200k for supply)"
      ]
    ],
    returns: %{type: :string, description: "Transaction hash hex string"}
  )

  # --- supply! ---

  @spec supply!(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          String.t()
  def supply!(asset, amount, on_behalf_of, opts) do
    case supply(asset, amount, on_behalf_of, opts) do
      {:ok, tx_hash} -> tx_hash
      {:error, reason} -> raise "supply failed: #{inspect(reason)}"
    end
  end

  api(:build_withdraw, "Build a V3 Pool withdraw call without signing or sending.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to withdraw"],
      amount: [kind: :value, description: "Amount to withdraw (raw integer, or max uint256 for full balance)"],
      to: [kind: :value, description: "Address that receives the withdrawn tokens"],
      opts: [kind: :value, default: [], description: ":network (default :ethereum)"]
    ],
    returns: %{type: "{:ok, map()} | {:error, term()}", description: "Pool address, hex calldata and zero ETH value"}
  )

  @spec build_withdraw(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, call()} | {:error, term()}
  def build_withdraw(asset, amount, to, opts \\ []) do
    with {:ok, asset_bin} <- Address.validate(asset),
         {:ok, to_bin} <- Address.validate(to) do
      build_pool_call(
        opts,
        "withdraw(address,uint256,address)",
        [asset_bin, amount, to_bin]
      )
    end
  end

  api(:withdraw, "Withdraw an asset from the Aave V3 Pool.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to withdraw"],
      amount: [kind: :value, description: "Amount to withdraw (raw integer, or max uint256 for full balance)"],
      to: [kind: :value, description: "Address that receives the withdrawn tokens"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :gas_limit (recommend ~200k for withdraw)"
      ]
    ],
    returns: %{
      # --- withdraw ---
      type: "{:ok, String.t()} | {:error, term()}",
      description: "Transaction hash hex string"
    }
  )

  @spec withdraw(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def withdraw(asset, amount, to, opts) do
    send_pool_tx(build_withdraw(asset, amount, to, opts), opts)
  end

  api(:withdraw!, "Withdraw an asset from the Aave V3 Pool. Raises on error.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to withdraw"],
      amount: [kind: :value, description: "Amount to withdraw (raw integer, or max uint256 for full balance)"],
      to: [kind: :value, description: "Address that receives the withdrawn tokens"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :gas_limit (recommend ~200k for withdraw)"
      ]
    ],
    # --- withdraw! ---
    returns: %{type: :string, description: "Transaction hash hex string"}
  )

  @spec withdraw!(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          String.t()
  def withdraw!(asset, amount, to, opts) do
    case withdraw(asset, amount, to, opts) do
      {:ok, tx_hash} -> tx_hash
      {:error, reason} -> raise "withdraw failed: #{inspect(reason)}"
    end
  end

  api(:build_borrow, "Build a V3 Pool borrow call without signing or sending.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to borrow"],
      amount: [kind: :value, description: "Amount to borrow (raw integer, not decimal-adjusted)"],
      on_behalf_of: [kind: :value, description: "Address that incurs the debt"],
      opts: [kind: :value, default: [], description: ":network (default :ethereum), :interest_rate_mode (:variable only)"]
    ],
    returns: %{type: "{:ok, map()} | {:error, term()}", description: "Pool address, hex calldata and zero ETH value"}
  )

  @spec build_borrow(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, call()} | {:error, term()}
  def build_borrow(asset, amount, on_behalf_of, opts \\ []) do
    with {:ok, rate} <- resolve_interest_rate_mode(Keyword.get(opts, :interest_rate_mode, :variable)),
         {:ok, asset_bin} <- Address.validate(asset),
         {:ok, obo_bin} <- Address.validate(on_behalf_of) do
      build_pool_call(
        opts,
        "borrow(address,uint256,uint256,uint16,address)",
        [asset_bin, amount, rate, @referral_code, obo_bin]
      )
    end
  end

  api(:borrow, "Borrow an asset from the Aave V3 Pool.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to borrow"],
      amount: [kind: :value, description: "Amount to borrow (raw integer, not decimal-adjusted)"],
      on_behalf_of: [kind: :value, description: "Address that incurs the debt"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :interest_rate_mode (:variable default; :stable is rejected locally), :gas_limit (recommend ~300k for borrow)"
      ]
    ],

    # --- borrow ---

    returns: %{
      type: "{:ok, String.t()} | {:error, term()}",
      description: "Transaction hash hex string"
    }
  )

  @spec borrow(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def borrow(asset, amount, on_behalf_of, opts) do
    send_pool_tx(build_borrow(asset, amount, on_behalf_of, opts), opts)
  end

  api(:borrow!, "Borrow an asset from the Aave V3 Pool. Raises on error.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to borrow"],
      amount: [kind: :value, description: "Amount to borrow (raw integer, not decimal-adjusted)"],
      on_behalf_of: [kind: :value, description: "Address that incurs the debt"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :interest_rate_mode (:variable default; :stable is rejected locally), :gas_limit (recommend ~300k for borrow)"
      ]

      # --- borrow! ---
    ],
    returns: %{type: :string, description: "Transaction hash hex string"}
  )

  @spec borrow!(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          String.t()
  def borrow!(asset, amount, on_behalf_of, opts) do
    case borrow(asset, amount, on_behalf_of, opts) do
      {:ok, tx_hash} -> tx_hash
      {:error, reason} -> raise "borrow failed: #{inspect(reason)}"
    end
  end

  api(:build_repay, "Build a V3 Pool repay call without signing or sending.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to repay"],
      amount: [kind: :value, description: "Amount to repay (raw integer, or max uint256 for full debt)"],
      on_behalf_of: [kind: :value, description: "Address whose debt is being repaid"],
      opts: [kind: :value, default: [], description: ":network (default :ethereum), :interest_rate_mode (:variable only)"]
    ],
    returns: %{type: "{:ok, map()} | {:error, term()}", description: "Pool address, hex calldata and zero ETH value"}
  )

  @spec build_repay(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, call()} | {:error, term()}
  def build_repay(asset, amount, on_behalf_of, opts \\ []) do
    with {:ok, rate} <- resolve_interest_rate_mode(Keyword.get(opts, :interest_rate_mode, :variable)),
         {:ok, asset_bin} <- Address.validate(asset),
         {:ok, obo_bin} <- Address.validate(on_behalf_of) do
      build_pool_call(
        opts,
        "repay(address,uint256,uint256,address)",
        [asset_bin, amount, rate, obo_bin]
      )
    end
  end

  api(:repay, "Repay a borrowed asset to the Aave V3 Pool.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to repay"],
      amount: [kind: :value, description: "Amount to repay (raw integer, or max uint256 for full debt)"],
      on_behalf_of: [kind: :value, description: "Address whose debt is being repaid"],
      opts: [
        kind: :value,
        # --- repay ---
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :interest_rate_mode (:variable default; :stable is rejected locally), :gas_limit (recommend ~200k for repay)"
      ]
    ],
    returns: %{
      type: "{:ok, String.t()} | {:error, term()}",
      description: "Transaction hash hex string"
    }
  )

  @spec repay(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def repay(asset, amount, on_behalf_of, opts) do
    send_pool_tx(build_repay(asset, amount, on_behalf_of, opts), opts)
  end

  api(:repay!, "Repay a borrowed asset to the Aave V3 Pool. Raises on error.",
    params: [
      asset: [kind: :value, description: "ERC-20 token contract address to repay"],
      amount: [kind: :value, description: "Amount to repay (raw integer, or max uint256 for full debt)"],
      on_behalf_of: [kind: :value, description: "Address whose debt is being repaid"],
      opts: [
        kind: :value,
        # --- repay! ---
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url. Optional: :network (default :ethereum), :interest_rate_mode (:variable default; :stable is rejected locally), :gas_limit (recommend ~200k for repay)"
      ]
    ],
    returns: %{type: :string, description: "Transaction hash hex string"}
  )

  @spec repay!(String.t() | binary(), non_neg_integer(), String.t() | binary(), keyword()) ::
          String.t()
  def repay!(asset, amount, on_behalf_of, opts) do
    case repay(asset, amount, on_behalf_of, opts) do
      {:ok, tx_hash} -> tx_hash
      {:error, reason} -> raise "repay failed: #{inspect(reason)}"
    end
  end

  # --- Private helpers ---

  @spec decode_account_data(String.t()) :: {:ok, UserAccountData.t()} | {:error, term()}
  defp decode_account_data(data) do
    with {:ok, values} <- Onchain.ABI.decode_response(@user_account_data_response, data, strict: true) do
      {:ok, UserAccountData.from_raw(values)}
    end
  end

  # call_many/2 decodes inner responses without forwarding strict mode.
  @spec build_account_data_calls(String.t(), [binary()]) :: [{String.t(), true, String.t()}]
  defp build_account_data_calls(pool_addr, user_bins) do
    Enum.map(user_bins, fn user ->
      {pool_addr, true, Onchain.ABI.encode_hex_call!("getUserAccountData(address)", [user])}
    end)
  end

  @spec collect_account_data([{boolean(), String.t()}]) ::
          {:ok, [UserAccountData.t()]} | {:error, term()}
  defp collect_account_data(results) do
    results
    |> Enum.reduce_while({:ok, []}, fn
      {true, data}, {:ok, acc} ->
        case decode_account_data(data) do
          {:ok, account} -> {:cont, {:ok, [account | acc]}}
          error -> {:halt, error}
        end

      {false, data}, _acc ->
        {:halt, {:error, {:multicall_call_failed, data}}}
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  @spec build_pool_call(keyword(), String.t(), [term()]) :: {:ok, call()} | {:error, term()}
  defp build_pool_call(opts, signature, args) do
    with {:ok, pool} <- Contracts.address(:pool, opts),
         {:ok, data} <- Onchain.ABI.encode_hex_call(signature, args) do
      {:ok, %{to: pool, data: data, value: 0}}
    end
  end

  @spec send_pool_tx({:ok, call()} | {:error, term()}, keyword()) :: {:ok, String.t()} | {:error, term()}
  defp send_pool_tx({:ok, call}, opts) do
    signer_opts = Keyword.drop(opts, [:network, :interest_rate_mode])
    Signer.send_transaction(call.to, Hex.decode!(call.data), signer_opts)
  end

  defp send_pool_tx({:error, _} = error, _opts), do: error

  @doc false
  # Maps :variable → 2. Deployed ValidationLogic accepts only VARIABLE; :stable
  # is rejected locally rather than encoded as vestigial mode 1.
  @spec resolve_interest_rate_mode(term()) ::
          {:ok, pos_integer()}
          | {:error, {:unsupported_interest_rate_mode, :stable}}
          | {:error, {:invalid_interest_rate_mode, term()}}
  defp resolve_interest_rate_mode(:variable), do: {:ok, @variable_rate}
  defp resolve_interest_rate_mode(:stable), do: {:error, {:unsupported_interest_rate_mode, :stable}}
  defp resolve_interest_rate_mode(other), do: {:error, {:invalid_interest_rate_mode, other}}
end
