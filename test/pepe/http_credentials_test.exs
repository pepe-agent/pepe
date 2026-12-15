defmodule Pepe.HttpCredentialsTest do
  use ExUnit.Case, async: false

  alias Pepe.Config
  alias Pepe.HttpTools
  alias Pepe.HttpTools.Credential
  alias Pepe.Tools.ManageHttp

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_httpcred_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    System.put_env("PEPE_TEST_CRED_PASS", "s3cret")

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      System.delete_env("PEPE_TEST_CRED_PASS")
      File.rm_rf(home)
    end)

    {:ok, ctx: %{agent: %Pepe.Config.Agent{name: "ops", system_prompt: "x", tools: []}}}
  end

  test "builds the header from what the person actually has" do
    basic = %{"type" => "basic", "username" => "app", "password" => "${PEPE_TEST_CRED_PASS}"}
    assert Credential.header(basic) == {:ok, {"Authorization", "Basic " <> Base.encode64("app:s3cret")}}

    bearer = %{"type" => "bearer", "token" => "exec:printf 'Bearer abc'"}
    assert Credential.header(bearer) == {:ok, {"Authorization", "Bearer abc"}}

    own = %{"type" => "header", "header" => "X-API-Key", "value" => "${PEPE_TEST_CRED_PASS}"}
    assert Credential.header(own) == {:ok, {"X-API-Key", "s3cret"}}

    assert Credential.header(%{basic | "password" => "${PEPE_TEST_CRED_UNSET}"}) == :error
  end

  test "a call signs in with the credential, over a header of the same name" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    test = self()

    Task.start_link(fn ->
      {:ok, socket} = :gen_tcp.accept(listen)
      {:ok, request} = :gen_tcp.recv(socket, 0)
      send(test, {:request, request})
      :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\ncontent-length: 2\r\nconnection: close\r\n\r\nok")
    end)

    Config.put_http_credential("n8n", %{"type" => "basic", "username" => "app", "password" => "${PEPE_TEST_CRED_PASS}"})

    Config.put_http_tool("ping", %{
      "url" => "http://127.0.0.1:#{port}/ping",
      "method" => "GET",
      "description" => "Ping",
      "headers" => %{"authorization" => "Bearer old"},
      "credential" => "n8n"
    })

    assert {:ok, out} = HttpTools.call("http__ping", %{})
    assert out =~ "HTTP 200"
    assert_receive {:request, request}
    assert request =~ "Basic " <> Base.encode64("app:s3cret")
    refute request =~ "Bearer old"
  end

  test "a call is not made when its credential cannot be read" do
    Config.put_http_credential("n8n", %{"type" => "bearer", "token" => "${PEPE_TEST_CRED_UNSET}"})
    Config.put_http_tool("ping", %{"url" => "http://127.0.0.1:1/", "description" => "Ping", "credential" => "n8n"})

    assert {:error, msg} = HttpTools.call("http__ping", %{})
    assert msg =~ "credential n8n"
  end

  test "set up and used from a conversation", %{ctx: ctx} do
    add = %{"action" => "add_credential", "name" => "n8n", "type" => "basic", "username" => "app"}

    assert {:error, msg} = ManageHttp.run(add, ctx)
    assert msg =~ "password"

    assert {:ok, msg} = ManageHttp.run(Map.put(add, "password", "${PEPE_TEST_CRED_PASS}"), ctx)
    refute msg =~ "WARNING"

    call = %{
      "action" => "add",
      "name" => "send_pin",
      "url" => "https://hooks.example.com/pin",
      "description" => "Send a PIN",
      "credential" => "n8n"
    }

    assert {:error, msg} = ManageHttp.run(%{call | "credential" => "nope"}, ctx)
    assert msg =~ "no credential named nope"
    assert {:ok, _} = ManageHttp.run(call, ctx)

    assert {:ok, list} = ManageHttp.run(%{"action" => "list"}, ctx)
    assert list =~ "credential n8n"
    assert list =~ "n8n (basic)"
    refute list =~ "PEPE_TEST_CRED_PASS"

    assert {:error, msg} = ManageHttp.run(%{"action" => "remove_credential", "name" => "n8n"}, ctx)
    assert msg =~ "send_pin"
  end

  test "a password typed in as it is, is reported" do
    typed = %{"type" => "bearer", "token" => "sk-live-abcdef0123456789abcdef"}
    assert [{"token", _}] = Credential.plaintext(typed)
    assert Credential.plaintext(%{"type" => "bearer", "token" => "exec:cat /x"}) == []
  end

  describe "update" do
    setup %{ctx: ctx} do
      {:ok, _} =
        ManageHttp.run(
          %{"action" => "add_credential", "name" => "n8n", "type" => "basic", "username" => "app", "password" => "${PEPE_TEST_CRED_PASS}"},
          ctx
        )

      {:ok, _} =
        ManageHttp.run(
          %{
            "action" => "add",
            "name" => "send_pin",
            "url" => "https://hooks.example.com/pin",
            "description" => "Send a PIN",
            "headers" => %{"Authorization" => "exec:printf x", "X-Trace" => "1"},
            "params" => %{"phone" => %{"type" => "string", "required" => true}}
          },
          ctx
        )

      :ok
    end

    test "switches to a credential and drops the old header without resending the call", %{ctx: ctx} do
      assert {:ok, _} =
               ManageHttp.run(
                 %{"action" => "update", "name" => "send_pin", "credential" => "n8n", "remove_headers" => ["authorization"]},
                 ctx
               )

      call = Config.http_tools()["send_pin"]
      assert call["credential"] == "n8n"
      assert call["headers"] == %{"X-Trace" => "1"}
      assert call["url"] == "https://hooks.example.com/pin"
      assert call["description"] == "Send a PIN"
      assert Map.has_key?(call["params"], "phone")
    end

    test "an empty credential signs the call out", %{ctx: ctx} do
      {:ok, _} = ManageHttp.run(%{"action" => "update", "name" => "send_pin", "credential" => "n8n"}, ctx)
      {:ok, _} = ManageHttp.run(%{"action" => "update", "name" => "send_pin", "credential" => ""}, ctx)
      refute Map.has_key?(Config.http_tools()["send_pin"], "credential")
    end

    test "a bad change is refused and nothing is saved", %{ctx: ctx} do
      before = Config.http_tools()["send_pin"]
      assert {:error, msg} = ManageHttp.run(%{"action" => "update", "name" => "send_pin", "credential" => "nope"}, ctx)
      assert msg =~ "no credential named nope"
      assert {:error, _} = ManageHttp.run(%{"action" => "update", "name" => "send_pin", "method" => "TRACE"}, ctx)
      assert Config.http_tools()["send_pin"] == before
    end

    test "an unknown call is refused", %{ctx: ctx} do
      assert {:error, msg} = ManageHttp.run(%{"action" => "update", "name" => "ghost", "url" => "https://x.example.com"}, ctx)
      assert msg =~ "no HTTP tool named ghost"
    end

    test "a header given in another capitalisation replaces the old one", %{ctx: ctx} do
      {:ok, _} =
        ManageHttp.run(
          %{"action" => "update", "name" => "send_pin", "headers" => %{"authorization" => "Bearer ${PEPE_TEST_CRED_PASS}"}},
          ctx
        )

      headers = Config.http_tools()["send_pin"]["headers"]
      assert headers["authorization"] == "Bearer ${PEPE_TEST_CRED_PASS}"
      refute Map.has_key?(headers, "Authorization")
    end

    test "merge adds headers and replaces params only when given" do
      current = %{"url" => "https://a.example.com", "headers" => %{"A" => "1"}, "params" => %{"p" => %{}}}
      merged = HttpTools.merge(current, %{"headers" => %{"B" => "2"}, "description" => "d"})
      assert merged["headers"] == %{"A" => "1", "B" => "2"}
      assert merged["params"] == %{"p" => %{}}
      assert merged["description"] == "d"
    end
  end
end
