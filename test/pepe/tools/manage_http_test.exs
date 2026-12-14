defmodule Pepe.Tools.ManageHttpTest do
  use ExUnit.Case, async: false

  alias Pepe.Config
  alias Pepe.Tools.ManageHttp

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_manage_http_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    {:ok, ctx: %{agent: %Pepe.Config.Agent{name: "ops", system_prompt: "x", tools: []}}}
  end

  @add %{
    "action" => "add",
    "name" => "send_pin",
    "url" => "https://hooks.example.com/pin",
    "description" => "Send a PIN",
    "headers" => %{"Authorization" => "Bearer ${N8N_TOKEN}"},
    "params" => %{"email" => %{"type" => "string", "required" => true}}
  }

  test "adds a call and tells how to grant it", %{ctx: ctx} do
    assert {:ok, msg} = ManageHttp.run(@add, ctx)
    assert msg =~ "http__send_pin"
    assert Config.http_tools()["send_pin"]["url"] == "https://hooks.example.com/pin"
    assert Config.http_tools()["send_pin"]["params"]["email"]["required"] == true
  end

  test "refuses a definition the runtime could not use", %{ctx: ctx} do
    assert {:error, msg} = ManageHttp.run(%{@add | "action" => "add"} |> Map.put("name", "Bad Name"), ctx)
    assert msg =~ "lowercase"
    assert Config.http_tools() == %{}
  end

  test "a token pasted in raw is saved and reported", %{ctx: ctx} do
    args = Map.put(@add, "headers", %{"Authorization" => "Bearer sk-live-abcdef0123456789abcdef"})
    assert {:ok, msg} = ManageHttp.run(args, ctx)
    assert msg =~ "revoke" or msg =~ "reissue" or msg =~ "environment"
  end

  test "list shows the host and the parameters, never the path or a header", %{ctx: ctx} do
    ManageHttp.run(Map.put(@add, "url", "https://hooks.example.com/secret-path"), ctx)
    assert {:ok, text} = ManageHttp.run(%{"action" => "list"}, ctx)

    assert text =~ "http__send_pin"
    assert text =~ "hooks.example.com"
    assert text =~ "email"
    refute text =~ "secret-path"
    refute text =~ "N8N_TOKEN"
  end

  test "remove deletes it, and an unknown one is an error", %{ctx: ctx} do
    ManageHttp.run(@add, ctx)
    assert {:ok, _} = ManageHttp.run(%{"action" => "remove", "name" => "send_pin"}, ctx)
    assert Config.http_tools() == %{}
    assert {:error, _} = ManageHttp.run(%{"action" => "remove", "name" => "send_pin"}, ctx)
  end

  test "says at once when a header cannot be resolved, and how to fix it", %{ctx: ctx} do
    assert {:ok, msg} = ManageHttp.run(Map.put(@add, "headers", %{"Authorization" => "${PEPE_TEST_HTTP_UNSET}"}), ctx)
    assert msg =~ "will not work yet"
    assert msg =~ "Authorization"
    assert msg =~ "secrets.vault_env"
    refute msg =~ "PEPE_TEST_HTTP_UNSET"
  end

  test "says nothing when the reference resolves", %{ctx: ctx} do
    assert {:ok, msg} = ManageHttp.run(Map.put(@add, "headers", %{"Authorization" => "exec:printf 'Basic abc'"}), ctx)
    refute msg =~ "will not work yet"
    refute msg =~ "revoke"
  end

  test "needs a calling agent" do
    assert {:error, _} = ManageHttp.run(@add, %{})
  end
end
