defmodule BestTempmail.JSON do
  @moduledoc false
  # Small JSON codec so the library has no dependencies on any Elixir
  # version (the built-in JSON module only arrived in Elixir 1.18).
  # Objects decode to maps with string keys, null to nil.

  # ---------------------------------------------------------------- encode

  def encode!(term), do: IO.iodata_to_binary(enc(term))

  defp enc(nil), do: "null"
  defp enc(true), do: "true"
  defp enc(false), do: "false"
  defp enc(i) when is_integer(i), do: Integer.to_string(i)
  defp enc(f) when is_float(f), do: :erlang.float_to_binary(f, [:short])
  defp enc(a) when is_atom(a), do: enc_str(Atom.to_string(a))
  defp enc(b) when is_binary(b), do: enc_str(b)

  defp enc(m) when is_map(m) do
    pairs = for {k, v} <- Enum.sort(Map.to_list(m)), do: [enc_str(to_string(k)), ?:, enc(v)]
    [?{, Enum.intersperse(pairs, ?,), ?}]
  end

  defp enc(l) when is_list(l), do: [?[, Enum.intersperse(Enum.map(l, &enc/1), ?,), ?]]

  defp enc_str(s), do: [?", for(<<c <- s>>, do: esc(c)), ?"]

  defp esc(?"), do: "\\\""
  defp esc(?\\), do: "\\\\"
  defp esc(?\n), do: "\\n"
  defp esc(?\r), do: "\\r"
  defp esc(?\t), do: "\\t"
  defp esc(c) when c < 0x20, do: "\\u" <> String.pad_leading(Integer.to_string(c, 16), 4, "0")
  defp esc(c), do: c

  # ---------------------------------------------------------------- decode

  def decode(bin) when is_binary(bin) do
    {v, rest} = value(ws(bin))
    "" = ws(rest)
    {:ok, v}
  rescue
    _ -> {:error, :invalid_json}
  catch
    _, _ -> {:error, :invalid_json}
  end

  defp ws(<<c, r::binary>>) when c in [?\s, ?\t, ?\n, ?\r], do: ws(r)
  defp ws(b), do: b

  defp value(<<?{, r::binary>>), do: object(ws(r), %{})
  defp value(<<?[, r::binary>>), do: array(ws(r), [])
  defp value(<<?", r::binary>>), do: string(r, [])
  defp value(<<"true", r::binary>>), do: {true, r}
  defp value(<<"false", r::binary>>), do: {false, r}
  defp value(<<"null", r::binary>>), do: {nil, r}
  defp value(b), do: number(b)

  defp object(<<?}, r::binary>>, m) when map_size(m) == 0, do: {m, r}

  defp object(<<?", r::binary>>, m) do
    {k, r1} = string(r, [])
    <<?:, r2::binary>> = ws(r1)
    {v, r3} = value(ws(r2))
    m1 = Map.put(m, k, v)

    case ws(r3) do
      <<?,, r4::binary>> -> object(ws(r4), m1)
      <<?}, r4::binary>> -> {m1, r4}
    end
  end

  defp array(<<?], r::binary>>, []), do: {[], r}

  defp array(b, acc) do
    {v, r} = value(b)

    case ws(r) do
      <<?,, r1::binary>> -> array(ws(r1), [v | acc])
      <<?], r1::binary>> -> {Enum.reverse([v | acc]), r1}
    end
  end

  defp string(<<?", r::binary>>, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), r}

  defp string(<<?\\, ?u, h::binary-size(4), r::binary>>, acc) do
    code = String.to_integer(h, 16)

    case r do
      <<?\\, ?u, l::binary-size(4), r1::binary>> when code in 0xD800..0xDBFF ->
        low = String.to_integer(l, 16)
        string(r1, [<<0x10000 + Bitwise.bsl(code - 0xD800, 10) + (low - 0xDC00)::utf8>> | acc])

      _ ->
        string(r, [<<code::utf8>> | acc])
    end
  end

  defp string(<<?\\, c, r::binary>>, acc) do
    ch =
      case c do
        ?n -> "\n"
        ?r -> "\r"
        ?t -> "\t"
        ?b -> "\b"
        ?f -> "\f"
        ?/ -> "/"
        ?\\ -> "\\"
        ?" -> "\""
      end

    string(r, [ch | acc])
  end

  defp string(b, acc) do
    n = run(b, 0)
    <<chunk::binary-size(n), r::binary>> = b
    true = String.valid?(chunk)
    string(r, [chunk | acc])
  end

  defp run(b, n) do
    case b do
      <<_::binary-size(n), c, _::binary>> when c != ?" and c != ?\\ -> run(b, n + 1)
      _ when n > 0 -> n
    end
  end

  defp number(b) do
    n = num_len(b, 0)
    <<num::binary-size(n), r::binary>> = b

    cond do
      String.contains?(num, ".") -> {String.to_float(num), r}
      String.contains?(num, ["e", "E"]) -> {String.to_float(String.replace(num, ~r/[eE]/, ".0e", global: false)), r}
      true -> {String.to_integer(num), r}
    end
  end

  defp num_len(b, n) do
    case b do
      <<_::binary-size(n), c, _::binary>> when c in ?0..?9 or c in [?-, ?+, ?., ?e, ?E] -> num_len(b, n + 1)
      _ when n > 0 -> n
    end
  end
end
