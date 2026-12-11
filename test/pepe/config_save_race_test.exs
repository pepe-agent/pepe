defmodule Pepe.ConfigSaveRaceTest do
  @moduledoc """
  Two saves that overlap must not break each other. They used to share one temp file, so one
  renamed it away and the other's rename failed with ENOENT, which surfaced as a rare failure
  in whatever test happened to be saving at the time.
  """
  use ExUnit.Case, async: false

  alias Pepe.Config

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_save_race_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    {:ok, home: home}
  end

  test "many overlapping saves all succeed and leave a valid file", %{home: home} do
    results =
      1..60
      |> Task.async_stream(fn n -> Config.save(%{"n" => n, "pad" => String.duplicate("x", 20_000)}) end,
        max_concurrency: 30,
        timeout: 30_000
      )
      |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert %{"n" => n} = home |> Path.join("config.json") |> File.read!() |> Jason.decode!()
    assert n in 1..60
  end

  test "no temp file is left behind", %{home: home} do
    Config.save(%{"a" => 1})
    assert File.ls!(home) == ["config.json"]
  end
end
