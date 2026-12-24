defmodule Onchain.Aave.Faucet do
  @moduledoc """
  Aave testnet faucet operations.

  Mints test ERC-20 tokens on Aave testnets (Sepolia). The faucet contract
  is testnet-only — calling `mint/4` with a mainnet network will return
  `{:error, {:unknown_contract, :faucet}}` from the address registry.

  ## Error Format

  Errors pass through from underlying modules:

  | Source | Error Shape |
  |--------|-------------|
  | `Onchain.Address.validate/1` | `{:error, {:invalid_address, input}}` |
  | `Onchain.Aave.Contracts.address/2` | `{:error, {:unknown_contract, :faucet}}` |
  | `Onchain.ABI.encode_hex_call/2` | `{:error, {:encode_error, ...}}` |
  | `Onchain.Signer.send_transaction/3` | `{:error, {:missing_option, ...}}`, `{:error, {:sign_error, ...}}`, etc. |

  ## Functions

  | Function | Purpose |
  |----------|---------|
  | `build_mint/4` | Build testnet mint calldata without signing |
  | `mint/4` | Mint test tokens from the faucet (returns tx hash) |
  | `mint!/4` | Same, raises on error |
  """

  use Descripex, namespace: "/aave/faucet"

  alias Onchain.Aave.Contracts
  alias Onchain.Address
  # --- mint ---
  alias Onchain.Hex
  alias Onchain.Signer

  @default_gas_limit 200_000

  api(:mint, "Mint test ERC-20 tokens from the Aave testnet faucet.",
    params: [
      token: [kind: :value, description: "ERC-20 token contract address to mint"],
      to: [kind: :value, description: "Recipient address"],
      amount: [kind: :value, description: "Amount to mint (raw integer, not decimal-adjusted)"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url, :network. Optional: :gas_limit (default 200k), :max_fee_per_gas, :max_priority_fee_per_gas"
      ]
    ],
    returns: %{
      type: "{:ok, String.t()} | {:error, term()}",
      description: "Transaction hash hex string"
    }
  )

  @spec mint(String.t() | binary(), String.t() | binary(), non_neg_integer(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def mint(token, to, amount, opts) do
    {network_opts, signer_opts} = split_opts(opts)

    with {:ok, call} <- build_mint(token, to, amount, network_opts) do
      Signer.send_transaction(call.to, Hex.decode!(call.data), signer_opts)
    end
  end

  api(:build_mint, "Build a testnet faucet call without signing or sending.",
    params: [
      token: [kind: :value, description: "ERC-20 token contract address to mint"],
      to: [kind: :value, description: "Recipient address"],
      amount: [kind: :value, description: "Raw token amount to mint"],
      opts: [kind: :value, description: "Required: :network (:sepolia or :base_sepolia)"]
    ],
    returns: %{
      type: "{:ok, map()} | {:error, term()}",
      description: "Faucet target, 0x-prefixed calldata and zero native value"
    }
  )

  @spec build_mint(String.t() | binary(), String.t() | binary(), non_neg_integer(), keyword()) ::
          {:ok, %{to: String.t(), data: String.t(), value: 0}} | {:error, term()}
  def build_mint(token, to, amount, opts) do
    with {:ok, token_bin} <- Address.validate(token),
         {:ok, to_bin} <- Address.validate(to),
         {:ok, faucet_addr} <- Contracts.address(:faucet, opts),
         {:ok, calldata_hex} <-
           Onchain.ABI.encode_hex_call("mint(address,address,uint256)", [token_bin, to_bin, amount]) do
      {:ok, %{to: faucet_addr, data: calldata_hex, value: 0}}
    end
  end

  api(:mint!, "Mint test ERC-20 tokens from the Aave testnet faucet. Raises on error.",
    params: [
      token: [kind: :value, description: "ERC-20 token contract address to mint"],
      to: [kind: :value, description: "Recipient address"],
      amount: [kind: :value, description: "Amount to mint (raw integer, not decimal-adjusted)"],
      opts: [
        kind: :value,
        description:
          "Required: :private_key, :nonce, :chain_id, :rpc_url, :network. Optional: :gas_limit (default 200k), :max_fee_per_gas, :max_priority_fee_per_gas"
      ]
    ],
    returns: %{type: :string, description: "Transaction hash hex string"}
  )

  @spec mint!(String.t() | binary(), String.t() | binary(), non_neg_integer(), keyword()) ::
          String.t()
  def mint!(token, to, amount, opts) do
    case mint(token, to, amount, opts) do
      {:ok, tx_hash} -> tx_hash
      {:error, reason} -> raise "mint failed: #{inspect(reason)}"
    end
  end

  # --- Private helpers ---

  # Splits opts into network lookup opts and signer opts, applying default gas limit.
  defp split_opts(opts) do
    {network, rest} = Keyword.pop(opts, :network, :ethereum)
    signer_opts = Keyword.put_new(rest, :gas_limit, @default_gas_limit)
    {[network: network], signer_opts}
  end
end
