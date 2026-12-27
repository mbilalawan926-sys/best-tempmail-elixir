defmodule BestTempmail do
  @moduledoc """
  Disposable email inboxes for automated tests. No dependencies.

      client = BestTempmail.new(api_key: System.get_env("BTM_API_KEY"))

      {:ok, code} =
        BestTempmail.with_inbox(client, fn inbox ->
          sign_up(inbox["address"])
          BestTempmail.wait_for_code!(client, inbox["address"], timeout: 60, filters: [subject: "verify"])
        end)

  Every function returns `{:ok, value}` or `{:error, exception}`; the `!`
  versions return the value or raise.
  """

  alias BestTempmail.{APIError, Client, ExtractionError, InvalidSignatureError, JSON, NoMessageError, TransportError}

  @version "1.0.0"
  @default_base_url "https://api.best-tempmail.com/v1"
  @max_server_wait 50
  @poll_interval_ms 2000
  # seconds, when a 429 inside a wait gives no Retry-After
  @default_backoff 5
  # a longer Retry-After is a real limit: return it
  @max_backoff 30
  @filters ~w(from subject q to body exclude_from exclude_subject attachment_name attachment_type
              has_attachments has_code has_link since until)a
  @paging ~w(limit offset order)a

  defmodule Client do
    @moduledoc "A configured client. Inspecting it never shows the API key."
    @enforce_keys [:base_url, :timeout]
    defstruct [:base_url, :timeout, :api_key]

    defimpl Inspect do
      def inspect(c, _opts) do
        "#BestTempmail.Client<#{c.base_url} key=#{if c.api_key, do: "set", else: "none"}>"
      end
    end

    defimpl String.Chars do
      def to_string(c), do: Kernel.inspect(c)
    end
  end

  def version, do: @version

  @doc """
  Options: `:api_key`, `:base_url`, `:timeout` (one HTTP request, in seconds;
  keep it above 55, the longest a long poll holds the connection).
  """
  @spec new(keyword()) :: Client.t()
  def new(opts \\ []) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    key =
      case opts[:api_key] do
        k when k in [nil, ""] -> nil
        k -> to_string(k)
      end

    %Client{
      base_url: String.trim_trailing(Keyword.get(opts, :base_url, @default_base_url), "/"),
      timeout: Keyword.get(opts, :timeout, 90),
      api_key: key
    }
  end

  @doc "Percent-encodes all but unreserved characters, so @ and + survive a path."
  def escape(value) do
    for <<c <- to_string(value)>>, into: "" do
      if c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?-, ?., ?_, ?~],
        do: <<c>>,
        else: "%" <> String.pad_leading(Integer.to_string(c, 16), 2, "0")
    end
  end

  # ------------------------------------------------------------------ http

  @doc """
  The plain HTTP layer: `{:ok, raw_body, headers}` with lowercased header
  names, or `{:error, %APIError{}}` for any non-2xx answer.
  """
  def request(%Client{} = c, method, path, query \\ [], body \\ nil) do
    qs =
      case query do
        [] -> ""
        q -> "?" <> Enum.map_join(q, "&", fn {k, v} -> escape(k) <> "=" <> escape(v) end)
      end

    url = String.to_charlist(c.base_url <> path <> qs)

    headers =
      [{~c"accept", ~c"application/json"}, {~c"user-agent", String.to_charlist("best-tempmail-elixir/" <> @version)}] ++
        if(c.api_key, do: [{~c"x-api-key", String.to_charlist(c.api_key)}], else: [])

    req =
      cond do
        body != nil -> {url, headers, ~c"application/json", JSON.encode!(body)}
        method == :post -> {url, headers, ~c"application/json", ""}
        true -> {url, headers}
      end

    http_opts = [timeout: c.timeout * 1000, connect_timeout: 15_000, autoredirect: false] ++ ssl_opts(c.base_url)

    case :httpc.request(method, req, http_opts, body_format: :binary) do
      {:ok, {{_, code, _}, rh, raw}} when code in 200..299 ->
        {:ok, raw, Enum.map(rh, fn {k, v} -> {to_string(k), to_string(v)} end)}

      {:ok, {{_, code, _}, rh, raw}} ->
        {:error, api_error(code, Enum.map(rh, fn {k, v} -> {to_string(k), to_string(v)} end), raw)}

      {:error, reason} ->
        {:error, %TransportError{message: "best-tempmail: #{method} #{path}: #{inspect(reason)}", reason: reason}}
    end
  end

  defp ssl_opts("https://" <> _) do
    [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end

  defp ssl_opts(_), do: []

  defp api_error(code, rh, raw) do
    p =
      case JSON.decode(raw) do
        {:ok, m} when is_map(m) -> m
        _ -> %{}
      end

    str = fn k -> if is_binary(p[k]), do: p[k] end

    msg =
      str.("error") || str.("message") ||
        (fn ->
           t = String.trim(raw)
           if String.length(t) > 200, do: String.slice(t, 0, 200) <> "...", else: t
         end).()

    retry =
      with {_, v} <- List.keyfind(rh, "retry-after", 0),
           {n, ""} <- Integer.parse(String.trim(v)) do
        n
      else
        _ -> nil
      end

    rid =
      str.("request_id") ||
        case List.keyfind(rh, "x-request-id", 0) do
          {_, v} -> v
          nil -> nil
        end

    %APIError{status: code, server_message: msg, request_id: rid, retry_after: retry, upgrade: str.("upgrade")}
  end

  defp call(c, method, path, query \\ [], body \\ nil) do
    with {:ok, raw, _} <- request(c, method, path, query, body) do
      if String.trim(raw) == "" do
        {:ok, %{}}
      else
        case JSON.decode(raw) do
          {:ok, v} ->
            {:ok, v}

          _ ->
            {:error, %TransportError{message: "best-tempmail: #{method} #{path} returned something that is not JSON"}}
        end
      end
    end
  end

  defp bang({:ok, v}), do: v
  defp bang({:error, e}), do: raise(e)

  # --------------------------------------------------------------- inboxes

  @doc "Options: `:username`, `:domain`, `:lifetime_minutes`. Returns the inbox map (\"address\", \"created_at\", ...)."
  def create_inbox(c, opts \\ []) do
    body = for k <- [:username, :domain, :lifetime_minutes], v = opts[k], v not in [nil, "", 0], into: %{}, do: {k, v}

    case call(c, :post, "/inboxes", [], if(body == %{}, do: nil, else: body)) do
      {:ok, %{"address" => a} = inbox} when is_binary(a) ->
        {:ok, inbox}

      {:ok, _} ->
        {:error, %TransportError{message: "best-tempmail: inbox created but the response carried no address"}}

      err ->
        err
    end
  end

  def create_inbox!(c, opts \\ []), do: bang(create_inbox(c, opts))

  def create_inboxes(c, count, opts \\ []) when is_integer(count) and count in 1..50 do
    call(
      c,
      :post,
      "/inboxes/bulk",
      [],
      if(opts[:domain], do: %{count: count, domain: opts[:domain]}, else: %{count: count})
    )
  end

  def get_inbox(c, address), do: call(c, :get, "/inboxes/" <> escape(address))

  @doc "Deleting an inbox that is already gone is not an error."
  def delete_inbox(c, address) do
    case call(c, :delete, "/inboxes/" <> escape(address)) do
      {:ok, _} -> :ok
      {:error, %APIError{status: 404}} -> :ok
      err -> err
    end
  end

  def get_domains(c) do
    with {:ok, j} <- call(c, :get, "/domains"), do: {:ok, if(is_list(j["domains"]), do: j["domains"], else: [])}
  end

  @doc "Creates an inbox, calls `fun.(inbox)`, and deletes the inbox afterwards even if `fun` raised. Returns `{:ok, result}`."
  def with_inbox(c, opts \\ [], fun)

  def with_inbox(c, opts, fun) do
    with {:ok, inbox} <- create_inbox(c, opts) do
      try do
        {:ok, fun.(inbox)}
      after
        delete_inbox(c, inbox["address"])
      end
    end
  end

  # -------------------------------------------------------------- messages

  defp build_query(opts, allowed) do
    case Enum.find(Keyword.keys(opts), &(&1 not in allowed)) do
      nil ->
        try do
          {:ok, for(k <- allowed, p <- param(k, Keyword.get(opts, k)), do: p)}
        catch
          {:bad, k, v} -> {:error, %ArgumentError{message: "bad value for #{k}: #{inspect(v)}"}}
        end

      k ->
        {:error, %ArgumentError{message: "unknown option: #{inspect(k)}"}}
    end
  end

  defp param(_, v) when v in [nil, ""], do: []
  defp param(k, v) when k in [:has_attachments, :has_code, :has_link] and is_boolean(v), do: [{k, to_string(v)}]
  defp param(:limit, v) when is_integer(v) and v in 1..200, do: [{:limit, Integer.to_string(v)}]
  defp param(:offset, v) when is_integer(v) and v in 0..5000, do: [{:offset, Integer.to_string(v)}]
  defp param(:order, v) when v in [:newest, :oldest, "newest", "oldest"], do: [{:order, to_string(v)}]

  defp param(k, v) when is_binary(v) and k not in [:limit, :offset, :order, :has_attachments, :has_code, :has_link] do
    if String.length(v) > 200, do: throw({:bad, k, v}), else: [{k, v}]
  end

  defp param(k, v), do: throw({:bad, k, v})

  @doc """
  Options: `:limit`, `:offset`, `:order` (`:newest` | `:oldest`), `:from`,
  `:subject`, `:q`, `:to`, `:body`, `:exclude_from`, `:exclude_subject`,
  `:attachment_name`, `:attachment_type`, `:has_attachments`, `:has_code`,
  `:has_link`, `:since`, `:until`. An unknown option is an error, so a typo
  never quietly matches everything.
  """
  def list_messages(c, address, opts \\ []) do
    with {:ok, q} <- build_query(opts, @paging ++ @filters) do
      call(c, :get, "/inboxes/#{escape(address)}/messages", q)
    end
  end

  @doc "The full message: text, html, headers, attachments."
  def get_message(c, address, id) do
    with {:ok, j} <- call(c, :get, "/inboxes/#{escape(address)}/messages/#{escape(id)}"), do: {:ok, j["message"]}
  end

  def get_otp(c, address, id), do: call(c, :get, "/inboxes/#{escape(address)}/messages/#{escape(id)}/otp")
  def get_links(c, address, id), do: call(c, :get, "/inboxes/#{escape(address)}/messages/#{escape(id)}/links")

  def download_attachment(c, address, id, index) when is_integer(index) and index >= 0 do
    with {:ok, raw, _} <- request(c, :get, "/inboxes/#{escape(address)}/messages/#{escape(id)}/attachments/#{index}") do
      {:ok, raw}
    end
  end

  # ----------------------------------------------------------------- waits

  @doc """
  Waits for a message and returns its summary map. Options: `:timeout`
  (seconds, default 60) and `:filters` (a keyword list of filters).

  Looks at mail that ALREADY arrived first: the long poll signals mail
  arriving and cannot see a message that landed before the call. With a
  filter it polls the listing, because the long poll cannot filter. The
  timeout is the caller's, across as many requests as it takes.
  """
  def wait_for_message(c, address, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 60)

    with {:ok, q0} <- build_query(Keyword.get(opts, :filters, []), @filters) do
      q = q0 ++ [{:limit, "1"}]
      base = "/inboxes/" <> escape(address)
      start = now_ms()
      deadline = start + round(timeout * 1000)

      case attempt(c, base <> "/messages", q, deadline) do
        {:ok, %{"messages" => [m | _]}} -> {:ok, m}
        {:ok, _} -> wait_loop(c, address, base, q, q0 != [], start, deadline)
        :busy -> wait_loop(c, address, base, q, q0 != [], start, deadline)
        err -> err
      end
    end
  end

  def wait_for_message!(c, address, opts \\ []), do: bang(wait_for_message(c, address, opts))

  defp wait_loop(c, address, base, q, filtered, start, deadline) do
    now = now_ms()

    cond do
      now >= deadline ->
        waited = :erlang.float_to_binary((now - start) / 1000, decimals: 1)
        {:error, %NoMessageError{message: "best-tempmail: no matching message arrived at #{address} within #{waited}s"}}

      filtered ->
        Process.sleep(min(deadline - now, @poll_interval_ms))

        case attempt(c, base <> "/messages", q, deadline) do
          {:ok, %{"messages" => [m | _]}} -> {:ok, m}
          {:ok, _} -> wait_loop(c, address, base, q, filtered, start, deadline)
          :busy -> wait_loop(c, address, base, q, filtered, start, deadline)
          err -> err
        end

      true ->
        secs = max(1, min(@max_server_wait, div(deadline - now + 999, 1000)))

        case attempt(c, base <> "/wait", [timeout: Integer.to_string(secs)], deadline) do
          :busy -> wait_loop(c, address, base, q, filtered, start, deadline)
          {:ok, %{"timed_out" => true}} -> wait_loop(c, address, base, q, filtered, start, deadline)
          {:ok, %{"message" => m}} when is_map(m) -> {:ok, m}
          {:ok, _} -> wait_loop(c, address, base, q, filtered, start, deadline)
          err -> err
        end
    end
  end

  # A short 429 inside a wait (for example too many waits open on one key)
  # means "try again in a moment", not "give up". Longer limits are returned.
  # Gives :busy after pausing when the server said it is busy.
  defp attempt(c, path, query, deadline) do
    case call(c, :get, path, query) do
      {:error, %APIError{status: 429, retry_after: ra}} = err ->
        pause = ra || @default_backoff

        if pause <= @max_backoff do
          Process.sleep(max(0, min(deadline - now_ms(), pause * 1000)))
          :busy
        else
          err
        end

      other ->
        other
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  def wait_for_otp(c, address, opts \\ []) do
    with {:ok, m} <- wait_for_message(c, address, opts), do: get_otp(c, address, m["id"])
  end

  @doc "Returns an `ExtractionError` rather than an empty code."
  def wait_for_code(c, address, opts \\ []) do
    case wait_for_otp(c, address, opts) do
      {:ok, %{"code" => code}} when is_binary(code) and code != "" -> {:ok, code}
      {:ok, r} -> extraction(r, "no verification code could be extracted from it")
      err -> err
    end
  end

  def wait_for_code!(c, address, opts \\ []), do: bang(wait_for_code(c, address, opts))

  def wait_for_action_url(c, address, opts \\ []) do
    with {:ok, m} <- wait_for_message(c, address, opts),
         {:ok, l} <- get_links(c, address, m["id"]) do
      case l["action_url"] do
        u when is_binary(u) and u != "" -> {:ok, u}
        _ -> extraction(l, "no clear call-to-action link was found in it")
      end
    end
  end

  defp extraction(r, what) do
    mid = if is_binary(r["message_id"]), do: r["message_id"]

    {:error,
     %ExtractionError{
       message: "best-tempmail: message #{mid || "?"} arrived but #{what}",
       message_id: mid,
       confidence: if(is_binary(r["confidence"]), do: r["confidence"])
     }}
  end

  def get_usage(c), do: call(c, :get, "/usage")
  def get_health(c), do: call(c, :get, "/health")

  # -------------------------------------------------------------- webhooks

  @doc """
  Verifies a webhook delivery and returns `{:ok, event}`. The body MUST be the
  raw bytes as received. `tolerance: 0` skips the replay check (tests only);
  the default is 300 seconds.
  """
  def verify_webhook(secret, timestamp, signature, body, opts \\ []) do
    tolerance = Keyword.get(opts, :tolerance, 300)
    bad = &{:error, %InvalidSignatureError{message: "best-tempmail: " <> &1}}

    cond do
      secret in [nil, ""] ->
        bad.("a signing secret is required")

      timestamp in [nil, ""] or signature in [nil, ""] ->
        bad.("missing timestamp or signature")

      true ->
        provided =
          case String.split(signature, ",", parts: 2) do
            [_, p] -> String.trim(p)
            [p] -> String.trim(p)
          end

        expected = Base.encode64(:crypto.mac(:hmac, :sha256, secret, [timestamp, ".", body]))

        cond do
          byte_size(provided) != byte_size(expected) or not :crypto.hash_equals(provided, expected) ->
            bad.("webhook signature does not match")

          tolerance > 0 and not fresh?(timestamp, tolerance) ->
            bad.("timestamp outside the tolerance")

          true ->
            case JSON.decode(body) do
              {:ok, ev} -> {:ok, ev}
              _ -> bad.("body is not JSON")
            end
        end
    end
  end

  defp fresh?(timestamp, tolerance) do
    case Integer.parse(timestamp) do
      {t, ""} -> abs(System.os_time(:second) - t) <= tolerance
      _ -> false
    end
  end
end
