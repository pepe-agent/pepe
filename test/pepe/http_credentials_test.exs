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
end
