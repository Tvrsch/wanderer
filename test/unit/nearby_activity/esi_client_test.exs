defmodule WandererApp.NearbyActivity.EsiClientTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity.EsiClient

  @fixtures Path.expand("fixtures", __DIR__)

  setup do
    previous = Application.get_env(:wanderer_app, :esi_req_options)
    Application.put_env(:wanderer_app, :esi_req_options, plug: {Req.Test, EsiClient})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:wanderer_app, :esi_req_options, previous),
        else: Application.delete_env(:wanderer_app, :esi_req_options)
    end)

    :ok
  end

  defp stub_json(status, body, headers \\ []) do
    test_pid = self()

    Req.Test.stub(EsiClient, fn conn ->
      send(test_pid, {:request, conn.request_path, conn.req_headers})

      headers
      |> Enum.reduce(conn, fn {name, value}, conn ->
        Plug.Conn.put_resp_header(conn, name, value)
      end)
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, Jason.encode!(body))
    end)
  end

  test "sends the pinned compatibility date and parses Last-Modified and Expires" do
    body = @fixtures |> Path.join("system_kills.json") |> File.read!() |> Jason.decode!()

    stub_json(200, body, [
      {"last-modified", "Sat, 28 Nov 2026 14:41:26 GMT"},
      {"expires", "Sat, 28 Nov 2026 15:41:26 GMT"}
    ])

    assert {:ok, %{body: ^body, last_modified: last_modified, expires: expires}} =
             EsiClient.system_kills()

    assert last_modified == ~U[2026-11-28 14:41:26Z]
    assert expires == ~U[2026-11-28 15:41:26Z]

    assert_received {:request, "/universe/system_kills", headers}
    assert {"x-compatibility-date", "2026-11-19"} in headers

    assert Enum.any?(headers, fn {name, value} ->
             name == "user-agent" and value =~ "Wanderer/"
           end)
  end

  test "missing date headers are nil" do
    stub_json(200, %{"skyhooks" => []})

    assert {:ok, %{last_modified: nil, expires: nil}} = EsiClient.raidable_skyhooks()
    assert_received {:request, "/skyhooks/raidable", _headers}
  end

  test "maps 404 to :not_found" do
    stub_json(404, %{"error" => "Not found"})
    assert {:error, :not_found} = EsiClient.sovereignty_systems()
  end

  test "maps 420 and 429 to :rate_limited" do
    stub_json(420, %{"error" => "Error limited"})
    assert {:error, :rate_limited} = EsiClient.raidable_skyhooks()

    stub_json(429, %{"error" => "Too many requests"})
    assert {:error, :rate_limited} = EsiClient.raidable_skyhooks()
  end

  test "maps any other status to {:status, status}" do
    stub_json(500, %{"error" => "Internal server error"})
    assert {:error, {:status, 500}} = EsiClient.system_kills()
  end
end
