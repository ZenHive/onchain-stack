defmodule Onchain.Tempo.CodecTest do
  use ExUnit.Case, async: true

  alias Onchain.Tempo.Codec

  test "byte strings reject odd lengths and repeated prefixes" do
    assert {:ok, <<0xAB>>} = Codec.decode_bytes("aB")
    assert :error = Codec.decode_bytes("abc")
    assert :error = Codec.decode_bytes("0x0xab")
    assert_raise ArgumentError, fn -> Codec.bytes("0x0xab") end
  end
end
