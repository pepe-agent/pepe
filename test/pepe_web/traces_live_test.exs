defmodule PepeWeb.TracesLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Pepe.Trace

  @endpoint PepeWeb.Endpoint

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_traces_live_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.RepoSetup.start!()

    # record one run to show up in the list, in this process's pdict
    Trace.start("assistant", "api:1", "read the readme")
    Trace.event({:tool_call, "read_file", ~s({"path":"README.md"})})
    Trace.event({:tool_result, "read_file", "the contents"})
    Trace.event({:assistant, "Here you go."})
    id = Trace.finish({:ok, "Here you go.", []})

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
      Process.delete(:pepe_trace)
    end)

    %{id: id}
  end

  defp conn, do: %{build_conn() | host: "localhost"}

  test "lists a recorded run" do
    {:ok, _view, html} = live(conn(), "/traces")
    assert html =~ "assistant"
    assert html =~ "read_file"
  end

  test "prices each run from its model calls, flat and grouped" do
    Trace.start("assistant", "api:cost", "expensive question")
    Trace.event({:usage, "gpt-4o", %{prompt_tokens: 1_000_000, completion_tokens: 0}})
    Trace.event({:usage, "gpt-4o", %{prompt_tokens: 1_000_000, completion_tokens: 0}})
    Trace.finish({:ok, "answer", []})

    {:ok, view, html} = live(conn(), "/traces")
    assert html =~ "5.00"
    assert render_click(view, "toggle_grouping", %{}) =~ "5.00"
  end

  test "pages through the list, 25 runs at a time" do
    for n <- 1..30 do
      Trace.start("assistant", "api:#{n}", "question #{n}.")
      Trace.finish({:ok, "answer", []})
    end

    {:ok, view, html} = live(conn(), "/traces")
    assert html =~ "1-25 of 31"
    assert html =~ "question 30."
    refute html =~ "read the readme"

    html = render_click(view, "page", %{"page" => "2"})
    assert html =~ "26-31 of 31"
    assert html =~ "read the readme"
    refute html =~ "question 30."

    # Out of range is clamped to the last page.
    assert render_click(view, "page", %{"page" => "9"}) =~ "26-31 of 31"
  end

  test "replays a run step by step" do
    {:ok, view, _html} = live(conn(), "/traces")
    id = Trace.recent("default") |> hd() |> Map.fetch!("id")
    html = render_click(view, "open", %{"scope" => "default", "id" => id})

    assert html =~ "read the readme"
    assert html =~ "read_file"
    assert html =~ "Here you go."
  end

  test "groups runs by session and expands to show the underlying runs" do
    Trace.start("assistant", "api:1", "second question, same session")
    Trace.event({:assistant, "another answer"})
    Trace.finish({:ok, "another answer", []})

    {:ok, view, _html} = live(conn(), "/traces")
    html = render_click(view, "toggle_grouping", %{})

    assert html =~ "api:1"
    assert html =~ "2 runs"
    refute html =~ "read the readme"

    key = Trace.recent("default") |> hd() |> Map.fetch!("session")
    expanded = render_click(view, "toggle_group", %{"key" => key})

    assert expanded =~ "read the readme"
    assert expanded =~ "second question, same session"
  end
end
