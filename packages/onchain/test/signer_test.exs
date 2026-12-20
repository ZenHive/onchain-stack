defmodule Onchain.SignerTest do
  use ExUnit.Case, async: true
  use Onchain.Hex

  alias Onchain.Signer
  alias Onchain.Signer.Secp256k1
  alias Onchain.SignerTest.Ed25519Backend
  alias Onchain.SignerTest.FixedSignature
  alias Onchain.SignerTest.HighSBackend
  alias Onchain.Typed

  doctest Signer

  @priv_key ~h[0x800509fa3e80882ad0be77c27505bdc91380f800d51ed80897d22f9fcc75f4bf]
  @address ~h[0x63Cc7c25e0cdb121aBb0fE477a6b9901889F99A7]
  @secp256k1_n 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
  @secp256k1_half_n div(@secp256k1_n, 2)

  describe "address/0 and chain_id/0 default name" do
    # The application supervises a signer under the default
    # `Onchain.Signer.Default` name (config :cartouche, :signer), so the
    # arg-less `address/0` and `chain_id/0` clauses resolve against it.
    test "address/0 returns a 20-byte address using the default name" do
      assert <<_::160>> = Signer.address()
    end

    test "chain_id/0 returns the configured chain id using the default name" do
      # config/test.exs sets :chain_id to :goerli (5).
      assert Signer.chain_id() == 5
    end
  end

  describe "sign_typed_data/3" do
    test "returns invalid identifiers before contacting the signer" do
      field = "to,uint256 ignored"
      types = %{"Root" => %Typed.Type{fields: [{field, :bool}]}}
      typed = %Typed{domain: %Typed.Domain{}, types: types, value: %{field => true}}

      assert {:error, :invalid_identifier} = Signer.sign_typed_data(typed, self(), [])
    end

    test "returns the metadata limit before contacting the signer" do
      name = String.duplicate("A", 4094)

      types = %{
        "Root" => %Typed.Type{fields: [{"items", {:array, name}}]},
        name => %Typed.Type{fields: [{"v", :bool}]}
      }

      value = %{"items" => List.duplicate(%{"v" => true}, 4097)}
      typed = %Typed{domain: %Typed.Domain{}, types: types, value: value}

      assert {:error, :metadata_limit} = Signer.sign_typed_data(typed, self(), [])
    end
  end

  describe "sign_direct/4" do
    test "backend carrier preserves the MFA digest and signature" do
      message = <<0, 255, 1, 128>>
      mfa = {Secp256k1, :sign, [@priv_key]}

      for chain_id <- [0, 1, 8453] do
        assert {:ok, signature} = Signer.sign_direct(message, @address, {Secp256k1, @priv_key}, chain_id)
        assert {:ok, ^signature} = Signer.sign_direct(message, @address, mfa, chain_id)
        assert Onchain.Recover.recover_eth(message, signature) == @address
      end
    end

    test "rejects an ed25519 backend before dispatching a signature" do
      assert {:error, {:algorithm_mismatch, :secp256k1, :ed25519}} =
               Signer.sign_direct("test", @address, {Ed25519Backend, self()}, 1)

      refute_received {:sign_payload, _}
    end

    test "produces a 65-byte EIP-155 signature recoverable to the address" do
      mfa = {Secp256k1, :sign, [@priv_key]}

      assert {:ok, <<_r::256, _s::256, _v::binary>> = sig} =
               Signer.sign_direct("test", @address, mfa, 0)

      assert byte_size(sig) == 65
      assert Onchain.Recover.recover_eth("test", sig) == @address
    end

    test "canonicalizes a high-s MFA signature so the packed s is at most n/2" do
      high_sig = high_s_signature("test")
      assert high_sig.s > @secp256k1_half_n

      mfa = {FixedSignature, :sign, [high_sig]}

      assert {:ok, <<_r::256, s::256, _v::binary>> = packed} =
               Signer.sign_direct("test", @address, mfa, 0)

      assert s <= @secp256k1_half_n
      assert Onchain.Recover.recover_eth("test", packed) == @address
    end
  end

  describe "{backend, config} carrier (pure-payload path)" do
    setup do
      {:ok, pid} = Signer.start_link(mfa: {Secp256k1, @priv_key}, name: nil)
      %{signer: pid}
    end

    test "address/1 resolves the address from the backend public key", %{signer: signer} do
      assert Signer.address(signer) == @address
    end

    test "address/1 returns the cached address on a subsequent call", %{signer: signer} do
      assert Signer.address(signer) == @address
      assert Signer.address(signer) == @address
    end

    test "sign/2 produces a signature recoverable to the address", %{signer: signer} do
      assert {:ok, sig} = Signer.sign("test", signer)
      assert byte_size(sig) == 65
      assert Onchain.Recover.recover_eth("test", sig) == @address
    end

    test "sign/3 on Base packs multi-byte EIP-155 v and normalize_signature/2 accepts it", %{
      signer: signer
    } do
      assert {:ok, sig} = Signer.sign("test", signer, chain_id: 8453)
      assert byte_size(sig) == 66

      <<_rs::binary-size(64), v_bin::binary>> = sig
      v = :binary.decode_unsigned(v_bin)
      assert (v - (8453 * 2 + 35)) in [0, 1]

      normalized = Onchain.RecoveryBit.normalize_signature(sig, :base, 8453)
      assert byte_size(normalized) == 65
      <<_::binary-size(64), base>> = normalized
      assert base in [0, 1]

      assert Onchain.Recover.recover_eth("test", sig) == @address
    end

    test "sign/2 uses the cached address on a subsequent call", %{signer: signer} do
      assert {:ok, sig1} = Signer.sign("test", signer)
      assert {:ok, sig2} = Signer.sign("test", signer)
      assert sig1 == sig2
      assert Onchain.Recover.recover_eth("test", sig2) == @address
    end

    test "canonicalizes a high-s backend signature so the packed s is at most n/2" do
      {:ok, pid} = Signer.start_link(mfa: {HighSBackend, @priv_key}, name: nil)

      assert {:ok, <<_r::256, s::256, _v::binary>> = packed} = Signer.sign("test", pid)
      assert s <= @secp256k1_half_n
      assert Onchain.Recover.recover_eth("test", packed) == @address
    end
  end

  describe "legacy MFA carrier" do
    test "start_link/1 still signs through a {module, function, args} triple" do
      {:ok, pid} = Signer.start_link(mfa: {Secp256k1, :sign, [@priv_key]}, name: nil)

      assert Signer.address(pid) == @address
      assert {:ok, sig} = Signer.sign("test", pid)
      assert Onchain.Recover.recover_eth("test", sig) == @address
    end

    test "canonicalizes a high-s MFA signature started through start_link/1" do
      high_sig = high_s_signature("test")
      {:ok, pid} = Signer.start_link(mfa: {FixedSignature, :sign, [high_sig]}, name: nil)

      assert {:ok, <<_r::256, s::256, _v::binary>>} = Signer.sign("test", pid)
      assert s <= @secp256k1_half_n
    end
  end

  @spec high_s_signature(binary()) :: Onchain.Signature.t()
  defp high_s_signature(message) do
    {:ok, sig} = Secp256k1.sign(message, @priv_key)
    %{sig | s: @secp256k1_n - sig.s, recid: nil}
  end
end
