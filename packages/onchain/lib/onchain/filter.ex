defmodule Onchain.Filter do
  @moduledoc """
  Poll an Ethereum node-side filter and deliver results to registered listeners.

  | Filter kind | HTTP (`Onchain.Filter.listen/1`) | WebSocket (default `Onchain.Subscription` handler) |
  | --- | --- | --- |
  | `:log` | `{:subscription, {:logs, id, log}}` | `{:subscription, {:logs, id, log}}` |
  | `:block` | `{:subscription, {:block_hashes, id, hashes}}` | `{:subscription, {:new_heads, id, head_map}}` |
  | `:pending` | `{:subscription, {:pending_transactions, id, hashes}}` | `{:subscription, {:pending_transactions, id, tx_hash}}` |

  Both transports deliver one `%Onchain.Filter.Log{}` per log. The HTTP ID is the
  node's filter ID and changes on expiry. WebSocket uses the subscription ID.
  HTTP sends nonempty lists of 32-byte binaries per poll. `eth_newBlockFilter`
  yields hashes only, while WebSocket delivers full headers and individual
  pending transaction hashes as hex strings.

  With `:events`, `Onchain.ABI.Event.decode_events/2` decodes matching logs,
  including tuple parameters. Listeners also receive `{:event, {name, params}, log}`
  before the raw log messages for that poll. Stopping the GenServer uninstalls
  the node-side filter.
  """

  use GenServer
  use Onchain.Hex

  alias Onchain.ABI.Event
  alias Onchain.ABI.FunctionSelector
  alias Onchain.Filter.Log
  alias Onchain.RPC

  require Logger

  @check_delay 3000
  @kinds [:log, :block, :pending]

  # Shutdown-budget ceiling for the `terminate/2` uninstall — see
  # `uninstall_filter/1`.
  @uninstall_timeout 2_000

  @doc """
  Starts a `Onchain.Filter` GenServer that polls an Ethereum node-side filter.

  ## Options

    * `:name` — registered name for the GenServer (defaults to `__MODULE__`)
    * `:kind` — `:log` (default), `:block`, or `:pending`
    * `:address` — contract address to filter on (log filters; omit to match any)
    * `:topics` — binary topic filters, following topic zero when `:events` is set
    * `:events` — list of `Onchain.ABI.FunctionSelector.t()` or signature strings;
      events are decoded and dispatched as `{:event, {name, params}, log}`
    * `:rpc_opts` — keyword list forwarded to `Onchain.RPC` calls
    * `:extra_data` — opaque value attached to every log/event message
    * `:check_delay` — milliseconds between filter polls (default 3000)
  """
  @spec start_link(Keyword.t()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    kind = Keyword.get(opts, :kind, :log)

    if kind not in @kinds do
      raise ArgumentError, "unknown filter kind: #{inspect(kind)}"
    end

    name = Keyword.get(opts, :name, __MODULE__)
    address = Keyword.get(opts, :address)
    topics = Keyword.get(opts, :topics, [])
    events = Keyword.get(opts, :events, [])
    rpc_opts = Keyword.get(opts, :rpc_opts, [])
    extra_data = Keyword.get(opts, :extra_data)
    check_delay = Keyword.get(opts, :check_delay, @check_delay)

    decoders = event_decoders(events)
    topics = Enum.map(topics, &Hex.encode_hex/1)

    all_topics =
      case Enum.map(Map.keys(decoders), &Hex.encode_hex/1) do
        [] -> topics
        [signature] -> [signature | topics]
        signatures -> [signatures | topics]
      end

    GenServer.start_link(
      __MODULE__,
      %{
        kind: kind,
        address: address,
        topics: all_topics,
        name: name,
        listeners: [],
        decoders: decoders,
        check_delay: check_delay,
        rpc_opts: rpc_opts,
        extra_data: extra_data
      },
      name: name
    )
  end

  @doc """
  Registers the calling process as a listener on `filter`.

  See the module documentation for the messages delivered for each kind.
  """
  @spec listen(GenServer.server()) :: :ok
  def listen(filter) do
    GenServer.cast(filter, {:listen, self()})
  end

  @doc false
  @impl true
  def init(%{check_delay: check_delay} = state) do
    Process.flag(:trap_exit, true)
    state = set_filter(state)
    Process.send_after(self(), :check_filter, check_delay)
    {:ok, state}
  end

  @doc false
  @impl true
  def terminate(_reason, state) do
    uninstall_filter(state)
    :ok
  end

  @doc false
  @impl true
  def handle_cast({:listen, pid}, %{listeners: listeners} = state) do
    {:noreply, Map.put(state, :listeners, [pid | listeners])}
  end

  @doc false
  @impl true
  def handle_info(:check_filter, %{check_delay: check_delay} = state) do
    Process.send_after(self(), :check_filter, check_delay)
    {:noreply, poll_filter(state)}
  end

  @spec event_decoders(list()) :: %{binary() => FunctionSelector.t()}
  defp event_decoders(events) do
    for event <- events, into: %{} do
      function_selector =
        case event do
          %FunctionSelector{
            types: [%{name: "_topic", type: {:uint, 256}, indexed: true} | rest_types]
          } ->
            %{event | types: rest_types}

          %FunctionSelector{} ->
            event

          event_abi when is_binary(event_abi) ->
            FunctionSelector.decode(event_abi)
        end

      {Event.event_signature(function_selector), function_selector}
    end
  end

  @spec set_filter(map()) :: map()
  defp set_filter(%{kind: :block, rpc_opts: rpc_opts} = state) do
    {:ok, filter_id} = RPC.new_block_filter(rpc_opts)
    Map.put(state, :filter_id, filter_id)
  end

  defp set_filter(%{kind: :pending, rpc_opts: rpc_opts} = state) do
    {:ok, filter_id} = RPC.new_pending_transaction_filter(rpc_opts)
    Map.put(state, :filter_id, filter_id)
  end

  defp set_filter(%{kind: :log, address: address, topics: topics, rpc_opts: rpc_opts} = state) do
    params = %{"topics" => topics}
    params = if address, do: Map.put(params, "address", Hex.encode_hex(address)), else: params
    {:ok, filter_id} = RPC.send_rpc("eth_newFilter", [params], rpc_opts)
    Map.put(state, :filter_id, filter_id)
  end

  @spec poll_filter(map()) :: map()
  defp poll_filter(%{filter_id: filter_id, name: name, rpc_opts: rpc_opts} = state) do
    case RPC.send_rpc("eth_getFilterChanges", [filter_id], rpc_opts) do
      {:ok, raw} ->
        dispatch_changes(state, raw)

      {:error, %{code: -32_000}} ->
        Logger.error("[Filter #{name}] Filter expired, restarting... Note: some logs may have been lost.")
        set_filter(state)

      {:error, error} ->
        Logger.error("[Filter #{name}] Error getting filter changes: #{inspect(error)}")
        state
    end
  end

  @spec dispatch_changes(map(), list()) :: map()
  defp dispatch_changes(%{kind: :log} = state, raw_logs) do
    %{listeners: listeners, decoders: decoders, extra_data: extra_data} = state

    {logs, events} =
      raw_logs
      |> Log.decode_logs()
      |> Enum.map(fn log -> %{log | extra_data: extra_data} end)
      |> parse_events(decoders)

    for listener <- listeners, {event, log} <- events do
      send(listener, {:event, event, log})
    end

    for listener <- listeners, log <- logs do
      send(listener, {:subscription, {:logs, state.filter_id, log}})
    end

    state
  end

  defp dispatch_changes(%{kind: kind, listeners: listeners} = state, raw_hashes) when kind in [:block, :pending] do
    hashes = Enum.map(raw_hashes, &Hex.decode_word!/1)

    if hashes != [] do
      type = if kind == :block, do: :block_hashes, else: :pending_transactions

      for listener <- listeners do
        send(listener, {:subscription, {type, state.filter_id, hashes}})
      end
    end

    state
  end

  @spec uninstall_filter(map()) :: :ok
  defp uninstall_filter(%{filter_id: filter_id, rpc_opts: rpc_opts} = state) when not is_nil(filter_id) do
    # The uninstall runs inside `terminate/2`, so it spends the caller's shutdown
    # budget: a supervisor gives a trapping child `:shutdown` ms (5_000 by
    # default) before killing it. `send_rpc/3` otherwise inherits the 30_000 ms
    # transport default, so an unresponsive node would hold the tree open past
    # that budget and be killed mid-call — the failure would never be logged.
    # Bound it well inside the default budget; a caller that set its own
    # `:timeout` in `:rpc_opts` keeps it.
    rpc_opts = Keyword.put_new(rpc_opts, :timeout, @uninstall_timeout)

    case RPC.send_rpc("eth_uninstallFilter", [filter_id], rpc_opts) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.warning("[Filter #{state.name}] Failed to uninstall filter #{inspect(filter_id)}: #{inspect(reason)}")
        :ok
    end
  rescue
    # Uninstall runs from terminate/2; any exception here would crash a
    # supervisor shutdown. The node-side filter then ages out on its own.
    # reach:disable-next-line bare_rescue
    exception ->
      Logger.warning(
        "[Filter #{state.name}] Failed to uninstall filter #{inspect(filter_id)}: #{Exception.message(exception)}"
      )

      :ok
  end

  defp uninstall_filter(_state), do: :ok

  @spec parse_events([Log.t()], %{binary() => FunctionSelector.t()}) :: {[Log.t()], list()}
  defp parse_events(logs, decoders) do
    events =
      logs
      |> Enum.with_index()
      |> Enum.group_by(fn {log, _} -> List.first(log.topics) end)
      |> Enum.flat_map(fn {topic, entries} ->
        case Map.get(decoders, topic) do
          nil ->
            []

          selector ->
            inputs = Enum.map(entries, &event_input/1)

            inputs
            |> Event.decode_events(selector)
            |> Enum.zip(entries)
            |> Enum.flat_map(&decoded_event/1)
        end
      end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    {logs, events}
  end

  @spec event_input({Log.t(), non_neg_integer()}) :: {binary(), [binary()]}
  defp event_input({log, _index}), do: {log.data, log.topics}

  @spec decoded_event({tuple(), {Log.t(), non_neg_integer()}}) :: list()
  defp decoded_event({{:ok, name, params}, {log, index}}), do: [{index, {{name, params}, log}}]

  defp decoded_event({{:error, error}, _}) do
    Logger.error("Error decoding log: #{inspect(error)}")
    []
  end
end
