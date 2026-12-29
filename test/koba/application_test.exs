defmodule Koba.ApplicationTest do
  use ExUnit.Case, async: true

  test "the repo starts before Jido, and the readers start last" do
    ids = Enum.map(Koba.Application.children(true), &Supervisor.child_spec(&1, []).id)
    position = fn id -> Enum.find_index(ids, &(&1 == id)) end

    assert position.(Koba.Repo) < position.(Koba.Jido)
    assert position.(Koba.Jido) < position.(KobaWeb.Endpoint)
    # K51-AC8: a second Koba stops before its first part that writes.
    assert position.(Koba.Repo) < position.(Koba.Alone)
    assert position.(Koba.Alone) < position.(Koba.Jido)
    # K29-AC12: a request can come at once, and it needs the key.
    assert position.(Koba.Api.Key) < position.(KobaWeb.Endpoint)
    # K34-AC5: a connector can come back at once. At the end, the connections close first.
    assert position.(Koba.Repo) < position.(Koba.Computers.Connections)
    assert position.(Koba.Computers.Connections) < position.(KobaWeb.Endpoint)

    assert Enum.take(ids, -17) == [
             Koba.Work.Programs,
             Koba.Work.Sampler,
             Koba.Analytics.Collector,
             Koba.Workflow.Continuation,
             Koba.Tasks.Supervisor,
             Koba.Tasks.Watcher,
             Koba.Work.Server,
             Koba.Work.QueueServer,
             Koba.Notices.Keeper,
             Koba.Observer.One,
             Koba.Observer.Poller,
             Koba.Cleanup.Poller,
             Koba.Pulls.Poller,
             Koba.Tasks.CatalogPoller,
             Koba.Sessions.Readers,
             Koba.Sessions.Poller,
             Koba.Workspace.Poller
           ]
  end

  test "K45-AC9 an error of the memory of the failures does not end Koba" do
    child =
      Enum.find(Koba.Application.children(true), fn child ->
        Supervisor.child_spec(child, []).id == Koba.Tickets.Activity
      end)

    assert {Koba.Keeper, :start_link, _} = Supervisor.child_spec(child, []).start
  end

  test "K36-AC16 a server has only the readers of GitHub and Linear" do
    ids = Enum.map(Koba.Application.server(), &Supervisor.child_spec(&1, []).id)
    # K45-AC6: a server has no page for it.
    refute Koba.Tickets.Activity in ids
    others = ids -- Enum.map(Koba.Application.children(true), &Supervisor.child_spec(&1, []).id)
    assert others == []

    assert Enum.drop(ids, 6) == [
             Koba.Computers.Connections,
             Koba.Work.Programs,
             KobaWeb.Endpoint,
             Koba.Observer.One,
             Koba.Observer.Poller,
             Koba.Pulls.Poller,
             Koba.Workspace.Poller
           ]
  end

  test "K34-AC15 no connector starts with Koba" do
    refute Enum.any?(Koba.Application.children(true), &(inspect(&1) =~ "Connector"))
  end

  test "K29-AC12 a test makes no key in the home folder of the owner" do
    ids = Enum.map(Koba.Application.children(false), &Supervisor.child_spec(&1, []).id)
    refute Koba.Api.Key in ids
  end
end
