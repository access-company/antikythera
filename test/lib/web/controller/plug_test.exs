# Copyright(c) 2015-2026 ACCESS CO., LTD. All rights reserved.

defmodule Antikythera.Controller.PlugTest do
  use ExUnit.Case
  alias Antikythera.Conn
  alias Antikythera.Test.ConnHelper

  defmodule TestPlug do
    def assign(conn, _opts), do: Conn.assign(conn, :plugged, true)
    def reject(conn, _opts), do: Conn.put_status(conn, 401)

    def reject_with_stream(conn, _opts) do
      conn
      |> Conn.send_chunked(401, %{})
      |> Conn.chunk("event: error\n\n")
    end
  end

  defmodule AssignController do
    use Antikythera.Controller

    plug(TestPlug, :assign, [])

    def stream(conn) do
      conn
      |> Conn.send_chunked(200, %{})
      |> Conn.assign(:action_calls, Map.get(conn.assigns, :action_calls, 0) + 1)
    end

    def regular(conn) do
      Conn.json(conn, 200, %{})
    end
  end

  defmodule RejectController do
    use Antikythera.Controller

    plug(TestPlug, :reject, [])

    def stream(conn) do
      Conn.send_chunked(conn, 200, %{})
    end

    def regular(conn) do
      Conn.json(conn, 200, %{})
    end
  end

  defmodule StreamRejectController do
    use Antikythera.Controller

    plug(TestPlug, :reject_with_stream, [])

    def stream(conn) do
      conn
      |> Conn.send_chunked(200, %{})
      |> Conn.assign(:action_called, true)
    end
  end

  # A conn for a new request has no status yet
  defp new_conn(), do: ConnHelper.make_conn(%{status: nil})

  test "runs plugs and the action on the first call of a streaming action" do
    conn = AssignController.__action__(new_conn(), :stream)
    assert conn.status == 200
    assert conn.assigns == %{plugged: true, action_calls: 1}
  end

  test "skips plugs and calls the action on later calls of a streaming action" do
    conn1 = AssignController.__action__(new_conn(), :stream)
    conn2 = AssignController.__action__(%{conn1 | assigns: %{action_calls: 1}}, :stream)
    # `:plugged` is not put again, as the plug doesn't run
    assert conn2.assigns == %{action_calls: 2}

    # The action calls `send_chunked/3` again on every call; plugs must stay skipped
    conn3 = AssignController.__action__(conn2, :stream)
    assert conn3.assigns == %{action_calls: 3}

    later_conn = %{
      conn1
      | chunked: %{enabled: true, chunks: [], action_called: {RejectController, :stream}}
    }

    conn4 = RejectController.__action__(later_conn, :stream)
    assert conn4.status == 200
  end

  test "runs plugs when a streaming conn is passed to another action" do
    conn1 = AssignController.__action__(new_conn(), :stream)
    conn2 = RejectController.__action__(conn1, :stream)
    assert conn2.status == 401
    assert conn2.chunked.action_called == {AssignController, :stream}
  end

  test "doesn't call the action on later calls when a plug rejects the first call by starting a stream" do
    conn1 = StreamRejectController.__action__(new_conn(), :stream)
    assert conn1.status == 401
    assert conn1.assigns == %{}

    conn2 =
      StreamRejectController.__action__(
        %{conn1 | chunked: Map.put(conn1.chunked, :chunks, [])},
        :stream
      )

    assert conn2.status == 401
    assert conn2.assigns == %{}
  end

  test "doesn't call the action when a plug rejects the first call of a streaming action" do
    conn = RejectController.__action__(new_conn(), :stream)
    assert conn.status == 401
    assert conn.chunked == %{}
  end

  test "runs plugs before a non-streaming action" do
    conn1 = AssignController.__action__(new_conn(), :regular)
    assert conn1.status == 200
    assert conn1.assigns == %{plugged: true}

    conn2 = RejectController.__action__(new_conn(), :regular)
    assert conn2.status == 401
    assert conn2.resp_body == ""
  end
end
