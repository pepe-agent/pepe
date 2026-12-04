defmodule Pepe.WebhookSessionKeyTest do
  use ExUnit.Case, async: false

  alias Pepe.Config
  alias Pepe.Webhooks

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_session_key_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp connect(slug, agent) do
    Config.put_webhook(slug, %{"provider" => "slack", "agent" => agent})
    Map.put(Config.get_webhook(slug), "slug", slug)
  end

  test "a connection alone with its agent keeps the plain key" do
    sales = connect("sales", "assistant")
    _other = connect("support", "helper")

    assert Webhooks.session_key(sales, "42") == "slack:assistant:42"
    assert {:ok, %{"slug" => "sales"}} = Webhooks.connection_for("slack", "assistant")
  end

  test "two connections on one agent keep their conversations apart" do
    first = connect("first", "assistant")
    second = connect("second", "assistant")

    assert Webhooks.session_key(first, "42") == "slack:assistant@first:42"
    assert Webhooks.session_key(second, "42") == "slack:assistant@second:42"
    assert {:ok, %{"slug" => "second"}} = Webhooks.connection_for("slack", "assistant@second")
  end

  test "an agent chosen for a channel follows its connection as others come and go" do
    connect("first", "assistant")
    Config.bind_channel_agent("slack:assistant:42", "helper")

    connect("second", "assistant")
    Config.bind_channel_agent("slack:assistant@second:42", "other")
    assert Config.channel_agent("slack:assistant@first:42") == "helper"
    assert Config.channel_agent("slack:assistant:42") == nil

    Config.delete_webhook("first")
    assert Config.channel_agent("slack:assistant:42") == "other"
    assert Config.channel_agent("slack:assistant@first:42") == nil
  end

  test "nothing is sent through a guess" do
    connect("first", "assistant")
    connect("second", "assistant")

    assert {:error, "more than one" <> _} = Webhooks.connection_for("slack", "assistant")
    assert {:error, "no slack connection" <> _} = Webhooks.connection_for("slack", "assistant@gone")
  end
end
