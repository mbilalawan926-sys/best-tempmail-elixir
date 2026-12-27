# Checks this package against the real API. Needs BTM_API_KEY. Exits 1 on any failure.
#   mix run examples/live_check.exs
key = System.get_env("BTM_API_KEY", "")

if key == "" do
  IO.puts(:stderr, "BTM_API_KEY is not set; refusing to run a live check that would test nothing.")
  System.halt(1)
end

c = BestTempmail.new(api_key: key)
{:ok, fails} = Agent.start_link(fn -> 0 end)

check = fn name, f ->
  try do
    case f.() do
      "" -> IO.puts("PASS  #{name}")
      d -> IO.puts("PASS  #{name}  (#{d})")
    end
  rescue
    e ->
      Agent.update(fails, &(&1 + 1))
      IO.puts("FAIL  #{name}: #{Exception.message(e)}")
  end
end

check.("usage", fn ->
  {:ok, u} = BestTempmail.get_usage(c)
  "plan #{u["plan"]}"
end)

check.("key not printable", fn ->
  if String.contains?(inspect(c), key), do: raise("leaked"), else: ""
end)

{:ok, %{"address" => a}} = BestTempmail.create_inbox(c)
check.("create inbox", fn -> a end)

check.("domains", fn ->
  {:ok, [_ | _]} = BestTempmail.get_domains(c)
  ""
end)

check.("every filter accepted", fn ->
  {:ok, _} = BestTempmail.list_messages(c, a, from: "a", to: "+x", has_code: true, order: :oldest, limit: 5)
  ""
end)

check.("filtered wait times out", fn ->
  {:error, %BestTempmail.NoMessageError{}} =
    BestTempmail.wait_for_message(c, a, timeout: 3, filters: [subject: "never"])

  ""
end)

check.("unfiltered wait honours 60s", fn ->
  t0 = System.monotonic_time(:millisecond)
  {:error, %BestTempmail.NoMessageError{}} = BestTempmail.wait_for_message(c, a, timeout: 60)
  s = (System.monotonic_time(:millisecond) - t0) / 1000
  if s < 59, do: raise("gave up early")
  "waited #{round(s)}s"
end)

check.("delete", fn ->
  :ok = BestTempmail.delete_inbox(c, a)
  ""
end)

check.("delete again", fn ->
  :ok = BestTempmail.delete_inbox(c, a)
  ""
end)

n = Agent.get(fails, & &1)
IO.puts(if n > 0, do: "\n#{n} FAILED", else: "\nALL PASSED")
System.halt(if n > 0, do: 1, else: 0)
