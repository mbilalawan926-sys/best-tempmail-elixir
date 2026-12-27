# Needs test/mock_server.py running: python3 test/mock_server.py 8765 &
defmodule BestTempmailTest do
  use ExUnit.Case, async: false

  alias BestTempmail.{APIError, ExtractionError, InvalidSignatureError, JSON, NoMessageError}

  @addr "nepu+signup@linsal.site"
  @key "test-key-0000"

  defp mock, do: System.get_env("BTM_MOCK_URL", "http://127.0.0.1:8765")
  defp client, do: BestTempmail.new(api_key: @key, base_url: mock() <> "/v1")
  defp ctl, do: BestTempmail.new(base_url: mock())

  defp reset(routes), do: {:ok, _, _} = BestTempmail.request(ctl(), :post, "/__mock/reset", [], %{routes: routes})

  defp requests do
    {:ok, raw, _} = BestTempmail.request(ctl(), :get, "/__mock/requests")
    {:ok, l} = JSON.decode(raw)
    l
  end

  defp waits, do: Enum.filter(requests(), &String.ends_with?(&1["path"], "/wait"))
  defp route(m, suffix, rs), do: %{method: m, path_suffix: suffix, responses: rs}
  defp js(s, b, h \\ %{}), do: %{status: s, json: b, headers: h}
  defp txt(s, t, h \\ %{}), do: %{status: s, text: t, headers: h}

  @summary %{
    id: "m1",
    from: "Shop <no@shop.com>",
    subject: "Your code",
    date: "2026-12-27T10:00:00.000Z",
    has_attachments: false,
    to: "nepu+signup@linsal.site"
  }

  defp listing(ms), do: js(200, %{messages: ms, has_more: false, scanned: length(ms), scan_limit_reached: false})

  defp refuse(ms) do
    reset([
      route("GET", "/wait", [txt(500, "this mock refuses the long poll")]),
      route("GET", "/otp", [js(200, %{message_id: "m1", code: "482913", confidence: "high"})]),
      route("GET", "/messages", [listing(ms)])
    ])
  end

  test "create_inbox sends no body when nothing is set, only set fields otherwise" do
    reset([route("POST", "/inboxes", [js(201, %{address: "a@b.site"})])])
    assert {:ok, %{"address" => "a@b.site"}} = BestTempmail.create_inbox(client())
    assert {:ok, _} = BestTempmail.create_inbox(client(), domain: "linsal.site", lifetime_minutes: 60)
    [r1, r2 | _] = requests()
    assert r1["body"] == ""
    assert JSON.decode(r2["body"]) == {:ok, %{"domain" => "linsal.site", "lifetime_minutes" => 60}}
  end

  test "plus-addressed address survives the path" do
    reset([route("GET", "", [js(200, %{address: @addr})])])
    {:ok, _} = BestTempmail.get_inbox(client(), @addr)
    assert hd(requests())["raw_path"] == "/v1/inboxes/nepu%2Bsignup%40linsal.site"
  end

  test "delete: 404 is success, 500 is not" do
    reset([route("DELETE", "", [js(404, %{error: "gone"})])])
    assert :ok = BestTempmail.delete_inbox(client(), @addr)
    reset([route("DELETE", "", [js(500, %{error: "boom"})])])
    assert {:error, %APIError{status: 500}} = BestTempmail.delete_inbox(client(), @addr)
  end

  test "list sends every filter and nothing else" do
    reset([route("GET", "/messages", [listing([])])])

    {:ok, _} =
      BestTempmail.list_messages(client(), @addr,
        until: "2026-12-28T00:00:00Z",
        limit: 20,
        offset: 40,
        order: :oldest,
        from: "github",
        subject: "verify",
        q: "confirm",
        to: "+signup",
        body: "click",
        exclude_from: "news",
        exclude_subject: "welcome",
        attachment_name: "invoice",
        attachment_type: "pdf",
        has_attachments: false,
        has_code: true,
        has_link: false,
        since: "2026-12-27T10:00:00Z"
      )

    assert hd(requests())["query"] == %{
             "limit" => "20",
             "offset" => "40",
             "order" => "oldest",
             "from" => "github",
             "subject" => "verify",
             "q" => "confirm",
             "to" => "+signup",
             "body" => "click",
             "exclude_from" => "news",
             "exclude_subject" => "welcome",
             "attachment_name" => "invoice",
             "attachment_type" => "pdf",
             "has_attachments" => "false",
             "has_code" => "true",
             "has_link" => "false",
             "since" => "2026-12-27T10:00:00Z",
             "until" => "2026-12-28T00:00:00Z"
           }

    assert {:error, %ArgumentError{}} = BestTempmail.list_messages(client(), @addr, frmo: "typo")
    assert {:error, %ArgumentError{}} = BestTempmail.list_messages(client(), @addr, limit: 0)
    assert {:error, %ArgumentError{}} = BestTempmail.list_messages(client(), @addr, has_code: "yes")
  end

  test "get_message reads the nested message and attachment shape" do
    reset([
      route("GET", "/m1", [
        js(200, %{
          success: true,
          message: %{
            id: "m1",
            text: "hi",
            attachments: [
              %{
                index: 0,
                filename: "a.pdf",
                mime: "application/pdf",
                size: 1234,
                downloadable: false,
                requires_plan: "pro"
              }
            ]
          }
        })
      ])
    ])

    {:ok, m} = BestTempmail.get_message(client(), @addr, "m1")
    assert m["text"] == "hi"
    assert hd(m["attachments"])["mime"] == "application/pdf"
  end

  test "guard: the mock really refuses the long poll" do
    refuse([])
    assert {:error, %APIError{status: 500}} = BestTempmail.wait_for_message(client(), @addr, timeout: 1)
  end

  test "wait_for_message finds mail that had already arrived" do
    refuse([@summary])
    assert {:ok, %{"id" => "m1"}} = BestTempmail.wait_for_message(client(), @addr, timeout: 5)
    assert waits() == []
  end

  test "wait_for_code finds mail that had already arrived" do
    refuse([@summary])
    assert {:ok, "482913"} = BestTempmail.wait_for_code(client(), @addr, timeout: 5)
    assert waits() == []
  end

  test "unfiltered wait long-polls when the inbox is empty" do
    reset([route("GET", "/wait", [js(200, %{message: @summary})]), route("GET", "/messages", [listing([])])])
    assert {:ok, %{"id" => "m1"}} = BestTempmail.wait_for_message(client(), @addr, timeout: 5)
    assert [%{"query" => %{"timeout" => "5"}}] = waits()
  end

  test "filtered wait never long-polls" do
    reset([route("GET", "/wait", [txt(500, "no")]), route("GET", "/messages", [listing([]), listing([@summary])])])

    assert {:ok, %{"id" => "m1"}} =
             BestTempmail.wait_for_message(client(), @addr, timeout: 10, filters: [subject: "code", has_code: true])

    q = List.last(requests())["query"]
    assert %{"subject" => "code", "has_code" => "true", "limit" => "1"} = q
    assert waits() == []
  end

  test "honours the timeout across several long polls" do
    reset([route("GET", "/wait", [js(200, %{message: nil, timed_out: true})]), route("GET", "/messages", [listing([])])])

    t0 = System.monotonic_time(:millisecond)
    assert {:error, %NoMessageError{}} = BestTempmail.wait_for_message(client(), @addr, timeout: 2.5)
    assert System.monotonic_time(:millisecond) - t0 >= 2400
    assert length(waits()) > 1
  end

  test "a short 429 during a wait pauses and keeps waiting; a long one is returned" do
    reset([
      route("GET", "/wait", [
        js(429, %{error: "Too many concurrent wait requests."}, %{"Retry-After" => "1"}),
        js(200, %{message: @summary})
      ]),
      route("GET", "/messages", [listing([])])
    ])

    t0 = System.monotonic_time(:millisecond)
    assert {:ok, %{"id" => "m1"}} = BestTempmail.wait_for_message(client(), @addr, timeout: 10)
    assert System.monotonic_time(:millisecond) - t0 >= 900
    assert length(waits()) == 2

    reset([
      route("GET", "/wait", [js(429, %{error: "Daily limit reached."}, %{"Retry-After" => "3600"})]),
      route("GET", "/messages", [listing([])])
    ])

    t1 = System.monotonic_time(:millisecond)
    assert {:error, %APIError{status: 429}} = BestTempmail.wait_for_message(client(), @addr, timeout: 10)
    assert System.monotonic_time(:millisecond) - t1 < 2000
  end

  test "wait_for_code returns an extraction error when no code could be found" do
    reset([
      route("GET", "/otp", [js(200, %{message_id: "m1", code: nil, confidence: "none"})]),
      route("GET", "/messages", [listing([@summary])])
    ])

    assert {:error, %ExtractionError{message_id: "m1"}} = BestTempmail.wait_for_code(client(), @addr, timeout: 2)
    assert_raise ExtractionError, fn -> BestTempmail.wait_for_code!(client(), @addr, timeout: 2) end
  end

  test "API error carries status, message, request id and retry-after" do
    reset([route("GET", "/usage", [js(429, %{error: "Slow down.", request_id: "req_1"}, %{"Retry-After" => "30"})])])
    assert {:error, %APIError{status: 429, retry_after: 30, request_id: "req_1"} = e} = BestTempmail.get_usage(client())
    assert Exception.message(e) =~ "429: Slow down."
    reset([route("GET", "/health", [txt(502, "<html>Bad Gateway</html>", %{"X-Request-ID" => "edge-9"})])])
    assert {:error, %APIError{request_id: "edge-9"} = e2} = BestTempmail.get_health(client())
    assert e2.server_message =~ "Bad Gateway"
  end

  test "sends the key, keyless sends none, the key is never printable" do
    reset([route("GET", "/usage", [js(200, %{plan: "free"})])])
    {:ok, _} = BestTempmail.get_usage(client())
    {:ok, _} = BestTempmail.get_usage(BestTempmail.new(base_url: mock() <> "/v1"))
    [r1, r2 | _] = requests()
    assert r1["headers"]["x-api-key"] == @key
    refute Map.has_key?(r2["headers"], "x-api-key")
    assert String.starts_with?(r1["headers"]["user-agent"], "best-tempmail-elixir/")
    refute inspect(client()) =~ @key
    refute to_string(client()) =~ @key
  end

  test "verifies webhook signatures" do
    body =
      ~s({"event":"message.received","timestamp":1766829600,"address":"a@b.site","message":{"id":"m1","subject":"Hi"}})

    sig = "v1,EQb7/NtzC0YwoxYyuSJqowVb4/YJYDvErWCVykNThJM="

    assert {:ok, %{"message" => %{"subject" => "Hi"}}} =
             BestTempmail.verify_webhook("whsec_test", "1766829600", sig, body, tolerance: 0)

    tampered = String.replace(body, "Hi", "Ho")

    assert {:error, %InvalidSignatureError{}} =
             BestTempmail.verify_webhook("whsec_test", "1766829600", sig, tampered, tolerance: 0)

    assert {:error, %InvalidSignatureError{}} = BestTempmail.verify_webhook("whsec_test", "1766829600", sig, body)

    assert {:error, %InvalidSignatureError{}} =
             BestTempmail.verify_webhook("other", "1766829600", sig, body, tolerance: 0)
  end

  test "JSON codec round-trips" do
    v = %{"a" => [1, -2.5, true, nil, "x\u00e9\n\u{1F600}"], "b" => %{}, "c" => []}
    assert JSON.decode(JSON.encode!(v)) == {:ok, v}
    assert JSON.decode(~s({"e": 1E2, "s": "\\u00e9\\ud83d\\ude00"})) == {:ok, %{"e" => 100.0, "s" => "é😀"}}
    assert JSON.decode("{bad") == {:error, :invalid_json}
  end
end
