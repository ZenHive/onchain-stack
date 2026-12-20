defmodule Onchain.TypedMetadataTest do
  use ExUnit.Case, async: true

  alias Onchain.Typed
  alias Onchain.Typed.Type

  test "only Solidity identifiers enter encodeType" do
    for bad <- ["to,uint256 ignored", "a b", "a()", "a,b", "1a", "", "a\n", "A:B", "é", String.duplicate("a", 4097)],
        {name, field, type} <- [{bad, "ok", :bool}, {"Root", bad, :bool}, {"Root", "ok", {:array, bad}}] do
      types = %{name => %Type{fields: [{field, type}]}}
      doc = document(name, types, %{})
      assert {:error, :invalid_identifier} = Typed.encode_type(name, types)
      assert {:error, :invalid_identifier} = Typed.deserialize(Map.put(doc, "value", %{}))
      assert {:error, :invalid_identifier} = Typed.hash_struct(name, %{}, types)
      assert {:error, :invalid_identifier} = Typed.encode(%Typed{types: types, value: %{}, domain: %Typed.Domain{}})
      assert {:error, "invalid_identifier"} = native("encode_type", doc)
      assert {:error, "invalid_identifier"} = native("hash", doc)
    end
  end

  test "encode_data_value rejects invalid custom type identifiers" do
    assert {:error, :invalid_identifier} = Type.encode_data_value(%{}, "Bad,Type", %{})
  end

  test "dependencies sort by bare name even when a suffix precedes the opening parenthesis" do
    types = %{
      "Root" => %Type{fields: [{"_b", "A$"}, {"$a1", "A"}]},
      "A$" => %Type{fields: [{"n", :bool}]},
      "A" => %Type{fields: [{"s", :string}]}
    }

    expected = "Root(A$ _b,A $a1)A(string s)A$(bool n)"
    assert Typed.encode_type("Root", types) == expected
    assert {:ok, ^expected} = native("encode_type", document("Root", types, %{}))
  end

  test "shared definitions consume the resolved metadata budget before coercion" do
    fields = for i <- 1..260, do: {"field#{i}", "Leaf"}
    types = %{"Root" => %Type{fields: fields}, "Leaf" => %Type{fields: [{String.duplicate("x", 4096), :bool}]}}
    assert {:error, reason} = native("encode_data", document("Root", types, %{}))
    assert reason =~ "type metadata limit exceeded"
  end

  test "array elements share one metadata budget for both ordinary and recursive schemas" do
    name = String.duplicate("A", 4094)

    for {type, value, reason} <- [{:bool, true, "struct metadata limit exceeded"}, {{:array, name}, [], "metadata_limit"}] do
      types = %{
        "Root" => %Type{fields: [{"items", {:array, name}}]},
        name => %Type{fields: [{"v", type}]}
      }

      item = %{"v" => value}
      doc = document("Root", types, %{"items" => [item]})
      assert {:ok, <<_::256>>} = native("encode_data", doc)
      large = put_in(doc, ["message", "items"], List.duplicate(item, 4097))
      assert {:error, error} = native("encode_data", large)
      assert error =~ reason
      assert {:error, :metadata_limit} = Typed.hash_struct("Root", large["message"], types)
    end
  end

  defp document(name, types, message) do
    %{
      "primaryType" => name,
      "domain" => %{},
      "types" => Map.new(types, fn {k, v} -> {k, Type.serialize(v)} end),
      "message" => message
    }
  end

  defp native(op, doc), do: Onchain.ABI.Native.consensus("typed", op, doc)
end
