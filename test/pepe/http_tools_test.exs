defmodule Pepe.HttpToolsTest do
  @moduledoc """
  A fixed HTTP tool: the operator writes the address, the method and the credential, the agent
  only fills in the declared parameters and never sees the rest.
  """
  use ExUnit.Case, async: false
  use Mimic

  alias Pepe.Config
  alias Pepe.HttpTools

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_http_tools_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    System.put_env("PEPE_TEST_HTTP_TOKEN", "s3cr3t-token")

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      System.delete_env("PEPE_TEST_HTTP_TOKEN")
      File.rm_rf(home)
    end)

    Config.put_http_tool("send_pin", %{
      "description" => "Send a one-time PIN to the e-mail registered on an account.",
      "url" => "https://hooks.example.com/send-pin",
      "method" => "POST",
      "headers" => %{"Authorization" => "Bearer ${PEPE_TEST_HTTP_TOKEN}"},
      "params" => %{
        "email" => %{"type" => "string", "description" => "Registered e-mail", "required" => true},
        "attempt" => %{"type" => "integer"}
      }
    })

    :ok
  end

  describe "naming" do
    test "http__ names are recognised" do
      assert HttpTools.http_tool?("http__send_pin")
      refute HttpTools.http_tool?("send_pin")
      refute HttpTools.http_tool?("mcp__x__y")
      refute HttpTools.http_tool?(nil)
    end

    test "a connection name is lowercase words joined by one underscore" do
      assert HttpTools.valid_name?("send_pin")
      assert HttpTools.valid_name?("check-account")
      refute HttpTools.valid_name?("Send")
      refute HttpTools.valid_name?("a__b")
      refute HttpTools.valid_name?("")
      refute HttpTools.valid_name?("a b")
    end
  end

  describe "validate/2" do
    test "accepts a complete definition" do
      assert :ok = HttpTools.validate("x", %{"url" => "https://a.b/c", "description" => "d"})
    end

    test "refuses what would be useless or unsafe to save" do
      assert {:error, _} = HttpTools.validate("Bad Name", %{"url" => "https://a.b", "description" => "d"})
      assert {:error, _} = HttpTools.validate("x", %{"url" => "ftp://a.b", "description" => "d"})
      assert {:error, _} = HttpTools.validate("x", %{"url" => "https://a.b"})
      assert {:error, _} = HttpTools.validate("x", %{"url" => "https://a.b", "description" => "d", "method" => "TRACE"})

      assert {:error, _} =
               HttpTools.validate("x", %{"url" => "https://a.b", "description" => "d", "params" => %{"p" => %{"type" => "file"}}})
    end
  end

  describe "specs_for/1" do
    test "shows the model only the description and the declared parameters" do
      assert [%{"function" => fun}] = HttpTools.specs_for(["http__send_pin"])
      assert fun["name"] == "http__send_pin"
      assert fun["description"] =~ "one-time PIN"
      assert Map.keys(fun["parameters"]["properties"]) |> Enum.sort() == ["attempt", "email"]
      assert fun["parameters"]["required"] == ["email"]
      assert fun["parameters"]["additionalProperties"] == false

      refute inspect(fun) =~ "hooks.example.com"
      refute inspect(fun) =~ "Authorization"
    end

    test "a wildcard offers every connection, an unknown name offers nothing" do
      Config.put_http_tool("check", %{"url" => "https://hooks.example.com/c", "description" => "d"})

      assert ["http__check", "http__send_pin"] =
               HttpTools.specs_for(["http__*"]) |> Enum.map(& &1["function"]["name"]) |> Enum.sort()

      assert [] = HttpTools.specs_for(["http__nope", "bash"])
    end

    test "Pepe.Tools.specs offers them next to the built-in tools" do
      names = ["read_file", "http__send_pin"] |> Pepe.Tools.specs() |> Enum.map(& &1["function"]["name"])
      assert "http__send_pin" in names
      assert "read_file" in names
    end
  end

  describe "call/2" do
    test "posts the declared parameters as JSON with the configured credential" do
      parent = self()

      Mimic.stub(Req, :request, fn opts ->
        send(parent, {:request, opts})
        {:ok, %Req.Response{status: 200, body: %{"sent" => true}}}
      end)

      assert {:ok, text} = HttpTools.call("http__send_pin", %{"email" => "a@b.com", "attempt" => 1})

      assert_receive {:request, opts}
      assert opts[:method] == :post
      assert opts[:url] == "https://hooks.example.com/send-pin"
      assert opts[:json] == %{"email" => "a@b.com", "attempt" => 1}
      assert opts[:headers] == [{"Authorization", "Bearer s3cr3t-token"}]
      assert opts[:redirect] == false

      assert text =~ "HTTP 200"
      assert text =~ ~s("sent":true)
    end

    test "a GET carries the parameters in the query string" do
      Config.put_http_tool("lookup", %{
        "description" => "d",
        "url" => "https://hooks.example.com/l",
        "method" => "GET",
        "params" => %{"q" => %{"type" => "string", "required" => true}}
      })

      parent = self()

      Mimic.stub(Req, :request, fn opts ->
        send(parent, {:request, opts})
        {:ok, %Req.Response{status: 200, body: "ok"}}
      end)

      assert {:ok, _} = HttpTools.call("http__lookup", %{"q" => "x"})
      assert_receive {:request, opts}
      assert opts[:method] == :get
      assert opts[:params] == [{"q", "x"}]
      refute Keyword.has_key?(opts, :json)
    end

    test "a status that is not 2xx is returned, because 'wrong PIN' often arrives as one" do
      Mimic.stub(Req, :request, fn _ -> {:ok, %Req.Response{status: 401, body: %{"valid" => false}}} end)
      assert {:ok, text} = HttpTools.call("http__send_pin", %{"email" => "a@b.com"})
      assert text =~ "HTTP 401"
      assert text =~ ~s("valid":false)
    end

    test "refuses a parameter that was not declared, without calling out" do
      Mimic.reject(&Req.request/1)
      assert {:error, msg} = HttpTools.call("http__send_pin", %{"email" => "a@b.com", "url" => "https://evil.example"})
      assert msg =~ "unknown parameter: url"
    end

    test "refuses a missing or blank required parameter" do
      Mimic.reject(&Req.request/1)
      assert {:error, "missing parameter: email"} = HttpTools.call("http__send_pin", %{})
      assert {:error, "missing parameter: email"} = HttpTools.call("http__send_pin", %{"email" => "  "})
    end

    test "refuses a value of the wrong type" do
      Mimic.reject(&Req.request/1)
      assert {:error, msg} = HttpTools.call("http__send_pin", %{"email" => "a@b.com", "attempt" => "one"})
      assert msg =~ "attempt must be a integer"
    end

    test "an unknown connection is refused" do
      assert {:error, "no such connection"} = HttpTools.call("http__nope", %{})
    end

    test "a failed call says so without leaking the address or the token" do
      Mimic.stub(Req, :request, fn _ -> {:error, %Req.TransportError{reason: :econnrefused}} end)
      assert {:error, msg} = HttpTools.call("http__send_pin", %{"email" => "a@b.com"})
      assert msg =~ "econnrefused"
      refute msg =~ "hooks.example.com"
      refute msg =~ "s3cr3t-token"
    end

    test "a very long answer is cut" do
      Mimic.stub(Req, :request, fn _ -> {:ok, %Req.Response{status: 200, body: String.duplicate("a", 50_000)}} end)
      assert {:ok, text} = HttpTools.call("http__send_pin", %{"email" => "a@b.com"})
      assert text =~ "[truncated]"
      assert byte_size(text) < 25_000
    end
  end

  describe "a header kept in a vault" do
    defp vault_tool(reference) do
      Config.put_http_tool("vaulted", %{
        "description" => "d",
        "url" => "https://hooks.example.com/v",
        "headers" => %{"Authorization" => reference}
      })
    end

    test "is read by running the command when the call is made" do
      vault_tool("exec:printf 'Basic %s' abc123")
      parent = self()

      Mimic.stub(Req, :request, fn opts ->
        send(parent, {:request, opts})
        {:ok, %Req.Response{status: 200, body: "ok"}}
      end)

      assert {:ok, _} = HttpTools.call("http__vaulted", %{})
      assert_receive {:request, opts}
      assert opts[:headers] == [{"Authorization", "Basic abc123"}]
    end

    test "that cannot be read stops the call, naming the header and not the command" do
      vault_tool("exec:false # op://Private/item/field")
      Mimic.reject(&Req.request/1)

      assert {:error, msg} = HttpTools.call("http__vaulted", %{})
      assert msg =~ "the Authorization header could not be resolved"
      assert msg =~ "secrets.vault_env"
      refute msg =~ "op://"
    end

    test "an unset environment variable stops the call the same way" do
      vault_tool("${PEPE_TEST_HTTP_UNSET}")
      Mimic.reject(&Req.request/1)

      assert {:error, msg} = HttpTools.call("http__vaulted", %{})
      assert msg =~ "could not be resolved"
    end
  end

  describe "through the tool runner" do
    test "runs, and wraps the answer as untrusted text" do
      Mimic.stub(Req, :request, fn _ -> {:ok, %Req.Response{status: 200, body: %{"ok" => true}}} end)

      call = %{"function" => %{"name" => "http__send_pin", "arguments" => ~s({"email":"a@b.com"})}}
      result = Pepe.Tools.run_only(call)

      assert result =~ "HTTP 200"
      refute Pepe.Tools.error?(result)
    end

    test "a refused call comes back as an error string the model can read" do
      call = %{"function" => %{"name" => "http__send_pin", "arguments" => "{}"}}
      result = Pepe.Tools.run_only(call)

      assert Pepe.Tools.error?(result)
      assert result =~ "missing parameter: email"
    end

    test "only an endpoint marked untrusted withdraws the run's pre-approved tools" do
      refute Pepe.Agent.Runtime.outside_content?("http__send_pin")

      Config.put_http_tool("tickets", %{"url" => "https://hooks.example.com/t", "description" => "d", "untrusted" => true})
      assert Pepe.Agent.Runtime.outside_content?("http__tickets")
    end
  end
end
