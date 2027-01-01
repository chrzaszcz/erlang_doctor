%% @doc Erlang Doctor API module.
-module(tr).

-behaviour(gen_server).

%% API - capturing, data manipulation
-export([start_link/0, start_link/1,
         start/0, start/1,
         trace_app/1,
         trace_apps/1,
         trace/1, trace/2,
         stop_tracing/0,
         stop/0,
         tab/0,
         table_info/0,
         set_tab/1,
         load/1,
         dump/1,
         clean/0]).

%% API - analysis
-export([select/0, select/1, select/2,
         filter/1, filter/2,
         filter_prev/2, filter_next/2,
         traceback/1, traceback/2,
         tracebacks/1, tracebacks/2,
         roots/1, root/1,
         range/1, range/2,
         ranges/1, ranges/2,
         call_tree_stat/0, call_tree_stat/1,
         reduce_call_trees/1,
         top_call_trees/0, top_call_trees/1, top_call_trees/2,
         print_sorted_call_stat/1, print_sorted_call_stat/2,
         sorted_call_stat/1, sorted_call_stat/2,
         call_stat/1, call_stat/2]).

%% API - utilities
-export([match_data/2, contains_data/2, contains_val/2, match_val/2,
         compile_pred/2, pred_fun/1, preds/0, delete_pred/1,
         compile_selector/2, selector_fun/1, selectors/0, delete_selector/1,
         records/1, do/1,
         lookup/1, lookup/2,
         next/1, seq_next/1, next/2, prev/1, seq_prev/1, prev/2,
         app_modules/1,
         mfarity/1,
         mfargs/2,
         ts/1,
         to_map/1,
         to_preview/3, preview/4]).

%% gen_server callbacks
-export([init/1,
         handle_call/3,
         handle_cast/2,
         handle_info/2,
         terminate/2,
         code_change/3]).

-type recipient() :: {pid(), boolean()}. % Recipient pid with a boolean indicating if it exists.

%% copied, not included from tr.hrl to make it self-contained
-record(tr, {index :: index(),
             pid :: pid(),
             event :: call | return | exception | send | recv,
             mfa = no_mfa :: mfa() | no_mfa,
             data :: term(),
             ts :: integer(),
             info = no_info :: recipient() | no_info}).

-define(MIN_PREVIEW_BYTES, 3).
-define(is_return(Event), (Event =:= return orelse Event =:= exception)).
-define(is_msg(Event), (Event =:= send orelse Event =:= recv)).

-type tr() :: #tr{}.
%% Trace record, storing one collected trace event.
%%
%% Record fields:
%% <ul>
%%  <li>`index' - {@link index()}</li>
%%  <li>`pid' - process in which the traced event occurred, {@link erlang:pid()}</li>
%%  <li>`event' - `call', `return' or `exception' for function traces; `send' or `recv' for messages.</li>
%%  <li>`mfa' - {@link erlang:mfa()} for function traces; `no_mfa' for messages.</li>
%%  <li>`data' - Argument list (for calls), returned value (for returns) or class and value (for exceptions).</li>
%%  <li>`ts' - Timestamp in microseconds.</li>
%%  <li>`info' - For `send' events it is a {@link recipient()} tuple; otherwise `no_info'.</li>
%% </ul>

-type pred(T) :: fun((T) -> boolean()).
%% Predicate returning `true' for matching terms of type `T'.
%%
%% For other terms, it can return a different value or fail.

-type pred_name() :: atom().
-type preds() :: #{pred_name() => binary()}.

-type selector_name() :: atom().
-type selectors() :: #{selector_name() => binary()}.
-type selector(Data) :: fun((tr()) -> Data).
%% Trace selector function.
%%
%% For selected traces, it returns `Data'. For other traces, it should fail.

-type call_count() :: non_neg_integer(). % Total number of aggregated calls.
-type acc_time() :: non_neg_integer(). % Total accumulated time.
-type own_time() :: non_neg_integer(). % Total own time (without other called functions).
-type pids() :: [pid()] | all. % A list of processes to trace. Default: `all'.
-type limit() :: pos_integer() | infinity. % Maximum number of items.
-type index() :: pos_integer(). % Unique, auto-incremented identifier of a {@link tr()} record.
-type table() :: atom(). % ETS table name.
-type table_info() :: #{tab := table(), generation := reference(), next_index := index()}.
-type mfargs() :: {module(), atom(), list()}. % Module, function and arguments.

-type init_options() :: #{tab => table(), limit => limit()}.
%% Initialization options.
%%
%% `tab' is the ETS table used for storing traces (default: `trace').
%% When size of `tab' reaches the optional `limit', tracing is stopped.

-type state() :: #{tab := table(),
                   generation := reference(),
                   funs := #{pred := preds(), selector := selectors()},
                   limit := limit(),
                   trace := none | trace_spec(),
                   tracer_pid := none | pid()}.

-type new_children_flags() :: all | first | none.
%% Describes which newly spawned children of specified processes to trace - none by default.
%% Handy for tracing a subtree of a process hierarchy, e.g. by tracing a supervisor,
%% its children, and newly started children.

-type trace_spec() :: #{modules := module_spec(),
                        pids := pids(),
                        new_children := new_children_flags(),
                        msg := message_event_types(),
                        msg_trigger := msg_trigger()}.
-type trace_options() :: #{modules => module_spec(),
                           pids => pids(),
                           new_children => new_children_flags(),
                           msg => message_event_types(),
                           msg_trigger => msg_trigger()}.
%% Options for tracing.

-type message_event_types() :: send | recv | all | none.
%% Message event types to trace. Default: `none'.

-type msg_trigger() :: after_traced_call | always.
%% Condition checked before collecting message traces for a process.
%%
%% `after_traced_call' (default) means that a process needs to call at least one traced
%% function before its message events start being collected.
%% `always' means that messages for all traced processes are collected.

-type module_spec() :: [module() | mfa()].
%% Specifies traced modules and/or individual functions. Default: `[]'.

-type erlang_trace_flags() :: [call | timestamp | send | 'receive'].
-type traced_pids_tab() :: none | ets:table().

-type tr_source() :: table() | [tr()].
%% Source of traces: an ETS table or a list of traces. Default: `tab()'.

-type fold_iterator() :: [tr()] | {table(), index() | '$end_of_table', order()}.
-type fold_state() :: #{iter := fold_iterator(), _ => _}.
-type fold_continuation() :: {continue | stop, fold_state()}.

-type range_options() :: #{tab => tr_source(),
                           max_depth => limit(),
                           max_traces => limit(),
                           trace_format => trace_format(),
                           output => range_output()}.

-type ranges_options() :: #{tab => tr_source(),
                            max_depth => limit(),
                            output => range_output()}.
%% Options for trace ranges.
%%
%% Optional `limit' is the maximum depth of calls in the returned ranges.
%% All traces (including messages) exceeding that depth are skipped.

-type range_output() :: complete | incomplete | all.
%% Which ranges to return. Incomplete ranges are missing at least one return.
%% By default, all ranges are returned.

-type traceback_options() :: #{tab => tr_source(),
                               format => list | root,
                               order => tb_order(),
                               max_depth => limit(),
                               trace_format => trace_format()}.

-type tb_options() :: #{tab => tr_source(),
                        output => tb_output(),
                        format => tb_format(),
                        order => tb_order(),
                        limit => limit()}.
%% Traceback options.
%%
%% Optional `limit' is the maximum number of tracebacks to collect
%% before filtering them according to `output'.

-type tb_output() :: shortest | longest | all.
%% Which tracebacks to return if they overlap. Default: `shortest'.

-type tb_format() :: list | tree | root.
%% Format in which tracebacks are returned.
%%
%% `list' (default) returns a list of tracebacks.
%% `tree' merges them into a list of trees.
%% `root' returns only the root of each tree.

-type tb_order() :: top_down | bottom_up.
%% Order of calls in each returned traceback. Default: `top_down'.

-type tb_tree() :: tr() | {tr(), [tb_tree()]}.
%% Multiple tracebacks with a common root merged into a tree structure.

-type tb_acc_tree() :: [{tr(), tb_acc_tree()}].
-type tb_acc_list() :: [[tr()]].
-type tb_acc() :: tb_acc_tree() | tb_acc_list().

-type sorted_call_stat_options() :: #{sort_by => call_stat_field(),
                                      key_format => {preview, pos_integer(), pos_integer()},
                                      order => order(),
                                      limit => limit(),
                                      tab => tr_source(),
                                      filter => call_stat_filter()}.
%% Options for sorted function call statistics.
%%
%% `sort_by' is the field to sort by (default: `acc_time').
%% `order' is ascending or descending (default: `desc').
%% `limit' is the maximum number of rows returned (default: `infinity').
%%
%% See {@link call_stat_options()} for remaining options.

-type call_stat_options() :: #{tab => tr_source(),
                               filter => call_stat_filter()}.
%% Options for function call statistics.
%%
%% `tab' is the ETS table or list of traces.
%% `filter' decides which function calls to include.
%%
%% See {@link call_stat_filter()} for filtering options.

-type order() :: asc | desc.
-type call_stat_field() :: count | acc_time | own_time.

-type call_stat_filter() :: all | complete | return | exception.
%% Decides which function calls should be included in the statistics.
%%
%% `all' (default) includes all calls, even unfinished ones, for which
%% times include only intervals observed up to the last function trace from the same process.
%% `complete' includes only calls with a matching return or exception trace.
%% `return' includes only calls that returned normally.
%% `exception' includes only calls that ended with an exception.

-type call_stat_result(Key) :: #{Key => {call_count(), acc_time(), own_time()}}.
-type call_depths(Key) :: #{Key => {integer(), pos_integer()}}.
-type call_stat_pid_all(Key) ::
    {tr() | no_tr, [Key | no_key], call_depths(Key)}.
-type call_stat_pid_filtered(Key) ::
    {tr() | no_tr, [no_key | {Key, own_time()}], #{Key => [{integer(), acc_time()}]}}.
-type call_stat_state(Key) ::
    {#{pid() => call_stat_pid_all(Key)}, call_stat_result(Key), all}
  | {#{pid() => call_stat_pid_filtered(Key)}, call_stat_result(Key),
     complete | return | exception}.

-type call() :: {call, {module(), atom(), list()}}.
-type result() :: {return | exception, any()}. % Result of a function call.
-type simple_tr() :: call() | result().

-type call_tree_stat_options() :: #{tab => table()}.
-type call_tree_stat_state() :: #{pid_states := map(), tab := ets:tid()}.

-type pid_call_state() :: [tree() | call()].

-type top_call_trees_output() :: reduced | complete.
%% Specifies the behaviour for overlapping call trees.
%%
%% `reduced' (default) hides subtrees, while `complete' keeps them.

-type top_call_trees_options() :: #{max_size => pos_integer(),
                                    min_count => call_tree_count(),
                                    min_time => acc_time(),
                                    output => top_call_trees_output()}.
%% Options for repeated call tree statistics.
%%
%% `min_time' is an optional minimum accumulated time of a tree.
%% `min_count' (default: 2) specifies minimum number of repetitions of a tree.
%% `max_size' (default: 10) specifies maximum number of listed call trees.

-type call_tree_count() :: pos_integer(). % Number of occurrences of a given call tree.

-record(node, {module :: module(),
               function :: atom(),
               args = [] :: list(),
               children = [] :: [#node{}],
               result :: result()}).

-type tree() :: #node{}.
%% Function call tree node.
%%
%% Record fields:
%% <ul>
%%  <li>`module' - module name</li>
%%  <li>`function' - function name</li>
%%  <li>`args' - argument list</li>
%%  <li>`children' - a list of child nodes, each of them being {@link tree()}</li>
%%  <li>`result' - return value or exception, {@link result()}</li>
%% </ul>

-type tree_item() :: {acc_time(), call_tree_count(), tree()}.
%% Function call tree with its accumulated time and number of repetitions.

-type trace_format() :: record | map | {preview, pos_integer(), pos_integer()}.
%% `{preview, MaxBytes, MaxLevel}' uses a textual preview at MaxLevel (root level 1).
%% Call arguments are previewed separately when each can receive at least three bytes.

-type lookup_options() :: #{tab => table(),
                            trace_format => trace_format()}.

-type prev_next_options() :: #{tab => table(),
                               pred => pred_name() | pred(tr()),
                               trace_format => trace_format()}.
%% Options for obtaining previous and next traces.
%%
%% `tab' is the ETS table with traces (default: `tab()').
%% `pred' filters trace records before formatting (default: allow any trace).
%% `trace_format' selects the result format (default: `record'). See {@link trace_format()}.

-type filter_prev_next_options() :: #{tab => table(),
                                      pred => pred_name() | pred(tr()),
                                      max_scanned => 0 | limit(),
                                      max_returned => 0 | limit(),
                                      trace_format => trace_format()}.

-export_type([tr/0, index/0, recipient/0]).

%% API - capturing, data manipulation

%% @doc Starts `tr' as part of a supervision tree.
%% @see start/1
-spec start_link() -> {ok, pid()}.
start_link() ->
    start_link(#{}).

%% @doc Start `tr' as part of a supervision tree.
%% @see start/1
-spec start_link(init_options()) -> {ok, pid()}.
start_link(Opts) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Opts, []).

%% @doc Starts `tr' as a stand-alone `gen_server'. Intended for interactive use.
%% @see start/1
-spec start() -> {ok, pid()}.
start() ->
    start(#{}).

%% @doc Starts `tr' as a stand-alone `gen_server'. Intended for interactive use.
%%
%% You can override the selected `Opts'.
-spec start(init_options()) -> {ok, pid()}.
start(Opts) ->
    gen_server:start({local, ?MODULE}, ?MODULE, Opts, []).

%% @doc Starts tracing of all modules in an application.
-spec trace_app(atom()) -> ok | {error, already_tracing}.
trace_app(App) ->
    trace_apps([App]).

%% @doc Starts tracing of all modules in all provided applications.
-spec trace_apps([atom()]) -> ok | {error, already_tracing}.
trace_apps(Apps) ->
    trace(lists:flatmap(fun app_modules/1, Apps)).

%% @doc Starts tracing of the specified functions/modules and/or message events.
%%
%% You can either provide a list of modules/functions or a more generic map of options.
-spec trace(module_spec() | trace_options()) -> ok | {error, already_tracing}.
trace(Modules) when is_list(Modules) ->
    trace(#{modules => Modules});
trace(Opts) ->
    DefaultOpts = #{modules => [], pids => all, new_children => none,
                    msg => none, msg_trigger => after_traced_call},
    Timeout = timer:minutes(1),
    gen_server:call(?MODULE, {start_trace, call, maps:merge(DefaultOpts, Opts)}, Timeout).

%% @doc Starts tracing of the specified functions/modules in specific processes.
-spec trace(module_spec(), pids()) -> ok | {error, already_tracing}.
trace(Modules, Pids) ->
    trace(#{modules => Modules, pids => Pids}).

%% @doc Stops tracing, disabling all trace specs.
%%
%% Any future messages from the Erlang tracer will be ignored.
-spec stop_tracing() -> ok | {error, not_tracing}.
stop_tracing() ->
    Timeout = timer:minutes(1),
    gen_server:call(?MODULE, {stop_trace, call}, Timeout).

%% @doc Stops the whole `tr' server process.
%% Purging compiled predicates kills processes still executing them.
-spec stop() -> ok.
stop() ->
    gen_server:stop(?MODULE).

%% @doc Returns the name of the current ETS trace table in use.
-spec tab() -> table().
tab() ->
    gen_server:call(?MODULE, get_tab).

-spec table_info() -> table_info().
table_info() ->
    gen_server:call(?MODULE, table_info).

%% @doc Sets a new ETS table for collecting traces, creating it if it doesn't exist.
-spec set_tab(table()) -> ok.
set_tab(Tab) when is_atom(Tab) ->
    gen_server:call(?MODULE, {set_tab, Tab}).

%% @doc Loads an ETS trace table from a file, and makes it the current table.
%%
%% Overwrites the current table if it is empty.
-spec load(file:name_all()) -> {ok, table()} | {error, any()}.
load(File) when is_binary(File) ->
    load(binary_to_list(File));
load(File) when is_list(File) ->
    gen_server:call(?MODULE, {load, File}, timer:minutes(2)).

%% @doc Dumps the `tab()' table to a file.
-spec dump(file:name_all()) -> ok | {error, any()}.
dump(File) when is_binary(File) ->
    dump(binary_to_list(File));
dump(File) when is_list(File) ->
    gen_server:call(?MODULE, {dump, File}, timer:minutes(2)).

%% @doc Removes all traces from the current ETS table.
-spec clean() -> ok.
clean() ->
    gen_server:call(?MODULE, clean).

%% API - analysis

%% @doc Returns a list of all collected traces from `tab()'.
-spec select() -> [tr()].
select() ->
    ets:tab2list(tab()).

%% @doc Selects data from matching traces from `tab()' with `ets:fun2ms(F)'.
-spec select(selector(Data)) -> [Data].
select(F) ->
    ets:select(tab(), ets:fun2ms(F)).

%% @doc Selects data from matching traces from `tab()' with `ets:fun2ms(F)'.
%%
%% Additionally, the selected traces have to contain `DataVal' in `#tr.data'.
%% `DataVal' can occur in (possibly nested) tuples, maps or lists.
-spec select(selector(Data), term()) -> [Data].
select(F, DataVal) ->
    MS = ets:fun2ms(F),
    SelectRes = ets:select(tab(), MS, 1000),
    select(MS, DataVal, [], SelectRes).

%% @doc Returns matching traces from `tab()'.
-spec filter(pred_name() | pred(tr())) -> [tr()].
filter(Pred) ->
    filter(Pred, tab()).

%% @doc Returns matching traces from {@link tr_source()}.
-spec filter(pred_name() | pred(tr()), tr_source()) -> [tr()].
filter(Pred, Tab) ->
    F = pred_fun(Pred),
    Traces = foldl(fun(Tr, State) -> filter_trace(F, Tr, State) end, [], Tab),
    lists:reverse(Traces).

-spec filter_prev(index() | tr(), filter_prev_next_options()) -> [tr() | map()].
filter_prev(From, Options) ->
    filter_from(desc, From, Options).

-spec filter_next(index() | tr(), filter_prev_next_options()) -> [tr() | map()].
filter_next(From, Options) ->
    filter_from(asc, From, Options).

filter_from(Dir, #tr{index = Index}, Options) ->
    filter_from(Dir, Index, Options);
filter_from(_, _, #{max_scanned := 0}) -> [];
filter_from(_, _, #{max_returned := 0}) -> [];
filter_from(Dir, Index, Options) when is_integer(Index) ->
    Tab = tab(Options),
    Opts = Options#{pred => pred_from_options(Options)},
    State = #{iter => fold_next({Tab, Index, Dir}), scanned => 0, returned => 0, traces => []},
    Filter = fun(T, S) -> filter_step(T, Opts, S) end,
    F = fun(S) -> fold_step(Filter, S) end,
    #{traces := Traces} = fold(F, State),
    lists:reverse(Traces).

filter_step(T, Opts = #{pred := Pred}, State = #{scanned := Scanned, returned := N, traces := Traces}) ->
    NewState = case pred(Pred, T) of
                   true -> State#{returned := N + 1, traces := [format_trace(T, Opts) | Traces]};
                   _ -> State
               end,
    apply_filter_limits(Opts, NewState#{scanned := Scanned + 1}).

apply_filter_limits(#{max_scanned := N}, State = #{scanned := N}) -> {stop, State};
apply_filter_limits(#{max_returned := N}, State = #{returned := N}) -> {stop, State};
apply_filter_limits(_, State) -> {continue, State}.

%% @doc Returns traceback of the first matching trace from {@link tr_source()}.
%%
%% Matching can be done with a predicate function, an index value or a `tr' record.
%% Fails if no trace is matched.
%%
%% @see traceback/2
-spec traceback(pred_name() | pred(tr()) | index() | tr()) -> [tr()].
traceback(Pred) ->
    traceback(Pred, #{}).

%% @doc Returns traceback of the first matching trace from {@link tr_source()}.
%%
%% Fails if no trace is matched.
%% The `limit' option does not apply.
-spec traceback(index() | tr(), traceback_options()) -> [tr() | map()] | tr() | map();
               (pred_name() | pred(tr()), tb_options()) -> [tr()] | tr() | tb_tree().
traceback(Index, Options = #{tab := Ts}) when is_integer(Index), is_list(Ts) ->
    traceback(fun(#tr{index = I}) -> Index =:= I end, Options);
traceback(T = #tr{}, Options = #{tab := Ts}) when is_list(Ts) ->
    traceback(fun(Tr) -> Tr =:= T end, Options);
traceback(From, Opts) when is_integer(From); is_record(From, tr) ->
    Tab = tab(Opts),
    T = lookup_trace(From, Tab),
    Options = maps:merge(#{format => list, order => top_down}, Opts),
    format_traceback(collect_tb_calls(T, Tab, Options), Options);
traceback(Pred, Options) when is_function(Pred, 1); is_atom(Pred) ->
    [Result] = tracebacks(Pred, Options#{limit => 1}),
    Result.

format_traceback(#{calls := [Root]}, #{format := root} = Options) ->
    format_trace(Root, Options);
format_traceback(#{calls := Calls}, #{format := list, order := top_down}) ->
    lists:reverse(Calls);
format_traceback(#{calls := Calls}, #{format := list, order := bottom_up}) ->
    Calls.

%% @doc Returns tracebacks of all matching traces from `tab()'.
%%
%% @see tracebacks/2
-spec tracebacks(pred_name() | pred(tr())) -> [[tr()]].
tracebacks(Pred) ->
    tracebacks(Pred, #{}).

%% @doc Returns tracebacks of all matching traces from {@link tr_source()}.
-spec tracebacks(pred_name() | pred(tr()), tb_options()) -> [[tr()]] | [tr()] | [tb_tree()].
tracebacks(Pred, Options) when is_map(Options) ->
    Tab = tab(Options),
    Output = maps:get(output, Options, shortest),
    Format = maps:get(format, Options, list),
    Limit = maps:get(limit, Options, infinity),
    InitialState = #{iter => fold_init(Tab), tbs => [], call_stacks => #{},
                     output => Output, format => Format,
                     count => 0, limit => Limit},
    PredF = pred_fun(Pred),
    Step = fun(T, S) -> tb_step(PredF, T, S) end,
    F = fun(S) -> fold_step(Step, S) end,
    #{tbs := TBs} = fold(F, InitialState),
    finalize_tracebacks(TBs, Output, Format, Options).

%% @doc Returns the root call of each {@link tb_tree()} from the provided list.
-spec roots([tb_tree()]) -> [tr()].
roots(Trees) ->
    lists:map(fun root/1, Trees).

%% @doc Returns the root call of the provided {@link tb_tree()}.
-spec root(tb_tree()) -> tr().
root(#tr{} = T) -> T;
root({#tr{} = T, _}) -> T.

%% @doc Returns a list of traces from `tab()' between the first matched call and the corresponding return.
%%
%% Matching can be done with a predicate function, an index value or a {@link tr()} record.
%% Fails if no trace is matched.
%%
%% @see range/2
-spec range(pred_name() | pred(tr()) | index() | tr()) -> [tr()].
range(Pred) ->
    range(Pred, #{}).

%% @doc Returns a list of traces from {@link tr_source()} between the first matched call and the corresponding return.
%%
%% Fails if no call is matched.
-spec range(index() | tr(), range_options()) -> [tr() | map()];
           (pred_name() | pred(tr()), ranges_options()) -> [tr()].
range(Index, Options = #{tab := Ts}) when is_integer(Index), is_list(Ts) ->
    range(fun(#tr{index = I}) -> Index =:= I end, Options);
range(T = #tr{}, Options = #{tab := Ts}) when is_list(Ts) ->
    range(fun(Tr) -> Tr =:= T end, Options);
range(From, Opts) when is_integer(From); is_record(From, tr) ->
    Tab = tab(Opts),
    #tr{event = call, index = Index, pid = Pid} = lookup_trace(From, Tab),
    Options = maps:merge(#{max_depth => infinity, output => all}, Opts),
    State = #{iter => {Tab, Index, asc}, pid => Pid, depth => 0, count => 0, traces => []},
    Step = fun(T, S) -> single_range_step(T, Options, S) end,
    F = fun(S) -> fold_step(Step, S) end,
    range_result(fold(F, State), Options);
range(Pred, Options) when is_function(Pred, 1); is_atom(Pred) ->
    hd(ranges(Pred, Options)).

%% @doc Returns lists of traces from `tab()' between matched calls and corresponding returns.
%%
%% @see ranges/2
-spec ranges(pred_name() | pred(tr())) -> [[tr()]].
ranges(Pred) ->
    ranges(Pred, #{}).

%% @doc Returns lists of traces from {@link tr_source()} between matched calls and corresponding returns.
-spec ranges(pred_name() | pred(tr()), ranges_options()) -> [[tr()]].
ranges(Pred, Options) when is_map(Options) ->
    Tab = tab(Options),
    Output = maps:get(output, Options, all),
    InitialState = maps:merge(#{traces => [], pid_states => #{}, max_depth => infinity}, Options),
    PredF = pred_fun(Pred),
    FinalState = foldl(fun(T, S) -> range_step(PredF, T, S) end, InitialState, Tab),
    complete_ranges(FinalState, Output) ++ incomplete_ranges(FinalState, Output).

complete_ranges(#{}, incomplete) ->
    [];
complete_ranges(#{traces := Traces}, Output) when Output =:= all;  Output =:= complete ->
    lists:reverse(Traces).

incomplete_ranges(#{}, complete) ->
    [];
incomplete_ranges(#{pid_states := States}, Output) when Output =:= all; Output =:= incomplete ->
    lists:sort([lists:reverse(Range) || #{trace := Range} <- maps:values(States)]).

%% @doc Prints sorted function call statistics for the selected traces from `tab()'.
%%
%% The statistics are sorted according to {@link acc_time()}, descending.
%% @see sorted_call_stat/1
%% @see print_sorted_call_stat/2
-spec print_sorted_call_stat(selector_name() | selector(_)) -> ok.
print_sorted_call_stat(KeyF) ->
    pretty_print_tuple_list(sorted_call_stat(KeyF)).

%% @doc Prints sorted function call statistics for the selected traces from {@link tr_source()}.
%%
%% The results can be sorted by call count or acc/own time, descending or ascending.
%% @see sorted_call_stat/2
-spec print_sorted_call_stat(selector_name() | selector(_), sorted_call_stat_options()) -> ok.
print_sorted_call_stat(KeyF, Options) ->
    pretty_print_tuple_list(sorted_call_stat(KeyF, Options)).

%% @doc Returns sorted function call statistics for the selected traces from `tab()'.
%%
%% The statistics are sorted according to {@link acc_time()}, descending.
%% @see call_stat/1
%% @see sorted_call_stat/2
-spec sorted_call_stat(selector_name() | selector(Key)) -> [{Key, call_count(), acc_time(), own_time()}].
sorted_call_stat(KeyF) ->
    sorted_call_stat(KeyF, #{}).

%% @doc Returns sorted function call statistics for the selected traces from {@link tr_source()}.
%%
%% The results can be sorted by call count or acc/own time, descending or ascending.
-spec sorted_call_stat(selector_name() | selector(Key), sorted_call_stat_options()) ->
    [{Key | binary() | list() | tuple() | map(), call_count(), acc_time(), own_time()}].
sorted_call_stat(KeyF, Options) ->
    SortBy = maps:get(sort_by, Options, acc_time),
    Stat = sort_call_stat(SortBy, call_stat(KeyF, maps:with([tab, filter], Options))),
    OrderedStat = case maps:get(order, Options, desc) of
                      asc -> Stat;
                      desc -> lists:reverse(Stat)
                  end,
    Rows = case maps:get(limit, Options, infinity) of
               infinity -> OrderedStat;
               Limit when is_integer(Limit), Limit > 0 -> lists:sublist(OrderedStat, Limit)
           end,
    case Options of
        #{} when not is_map_key(key_format, Options) -> Rows;
        #{key_format := {preview, MaxBytes, MaxLevel}}
          when is_integer(MaxBytes), MaxBytes >= ?MIN_PREVIEW_BYTES,
               is_integer(MaxLevel), MaxLevel >= 1 ->
            [{preview_term(Key, MaxBytes, 0, MaxLevel), Count, Acc, Own}
             || {Key, Count, Acc, Own} <- Rows]
    end.

%% @doc Returns call time statistics for traces selected from `tab()'.
%%
%% @see call_stat/2
-spec call_stat(selector_name() | selector(Key)) -> call_stat_result(Key).
call_stat(KeyF) ->
    call_stat(KeyF, #{}).

%% @doc Returns call time statistics for traces selected from {@link tr_source()}.
%%
%% Calls are aggregated by `Key' returned by `KeyF'.
-spec call_stat(selector_name() | selector(Key), call_stat_options()) -> call_stat_result(Key).
call_stat(Selector, Options) ->
    KeyF = selector_fun(Selector),
    Tab = tab(Options),
    Filter = maps:get(filter, Options, all),
    {ProcessStates, Stat, Filter} = foldl(fun(Tr, State) -> call_stat_step(KeyF, Tr, State) end,
                                          {#{}, #{}, Filter}, Tab),
    case Filter of
        all -> maps:fold(fun add_unfinished_time/3, Stat, ProcessStates);
        _ -> Stat
    end.

%% API - utilities

-spec records(module()) -> #{atom() => [atom()]} | {error, module_not_found | no_abstract_code}.
records(Module) when is_atom(Module) ->
    case code:get_object_code(Module) of
        {Module, Beam, _} -> read_records(Beam);
        error -> {error, module_not_found}
    end.

read_records(Beam) ->
    case beam_lib:chunks(Beam, [abstract_code]) of
        {ok, {_, [{abstract_code, {_, Forms}}]}} ->
            maps:from_list([{Name, [field_name(F) || F <- Fields]}
                            || {attribute, _, record, {Name, Fields}} <- Forms]);
        _ ->
            {error, no_abstract_code}
    end.

field_name({record_field, _, {atom, _, Name}}) -> Name;
field_name({record_field, _, {atom, _, Name}, _}) -> Name;
field_name({typed_record_field, Field, _}) -> field_name(Field).

-spec compile_pred(pred_name(), binary()) -> pred(term()) | {error, already_exists}.
compile_pred(Name, Source) ->
    compile_fun(pred, Name, Source).

-spec pred_fun(pred_name()) -> pred(term());
              (pred(T)) -> pred(T).
pred_fun(Pred) ->
    resolve_fun(pred, Pred).

-spec pred_from_options(prev_next_options() | filter_prev_next_options()) -> pred(tr()).
pred_from_options(Options) ->
    pred_fun(maps:get(pred, Options, fun(_) -> true end)).

-spec preds() -> preds().
preds() ->
    gen_server:call(?MODULE, {list_funs, pred}).

-spec delete_pred(pred_name()) -> ok | {error, not_found}.
delete_pred(Name) when is_atom(Name) ->
    gen_server:call(?MODULE, {delete_fun, pred, Name}).

-spec compile_selector(selector_name(), binary()) -> selector(term()) | {error, already_exists}.
compile_selector(Name, Source) ->
    compile_fun(selector, Name, Source).

-spec selector_fun(selector_name()) -> selector(term());
                  (selector(Key)) -> selector(Key).
selector_fun(Selector) ->
    resolve_fun(selector, Selector).

-spec selectors() -> selectors().
selectors() ->
    gen_server:call(?MODULE, {list_funs, selector}).

-spec delete_selector(selector_name()) -> ok | {error, not_found}.
delete_selector(Name) when is_atom(Name) ->
    gen_server:call(?MODULE, {delete_fun, selector, Name}).

compile_fun(Kind, Name, Source) when is_atom(Name) ->
    case gen_server:call(?MODULE, {compile_fun, Kind, Name, Source}) of
        {error, already_exists} = Error -> Error;
        {error, Reason} -> error(Reason);
        F -> F
    end.

resolve_fun(Kind, Name) when is_atom(Name) ->
    case gen_server:call(?MODULE, {get_fun, Kind, Name}) of
        {error, not_found} -> error(not_found, [Name]);
        F -> F
    end;
resolve_fun(_, F) when is_function(F, 1) ->
    F.

compiled_module(Kind, Name) ->
    list_to_atom("tr_compiled_" ++ atom_to_list(Kind) ++ "_" ++ atom_to_list(Name)).

parse_fun(Kind, Source) ->
    {ok, Tokens, Line} = erl_scan:string(unicode:characters_to_list(Source)),
    Form = case lists:last(Tokens) of
               {dot, _} -> Tokens;
               _ -> Tokens ++ [{dot, Line}]
           end,
    {ok, [{'fun', Anno, {clauses, Clauses}}]} = erl_parse:parse_exprs(Form),
    [{clause, _, [_], _, _} | _] = Clauses,
    {function, Anno, Kind, 1, Clauses}.

compile_fun_module(Kind, Mod, Source) ->
    Anno = erl_anno:new(1),
    Defaults = #{mfa => no_mfa, info => no_info},
    Fields = [{record_field, Anno, {atom, Anno, Field},
               erl_parse:abstract(maps:get(Field, Defaults, undefined))}
              || Field <- record_info(fields, tr)],
    Forms = [{attribute, Anno, module, Mod},
             {attribute, Anno, export, [{Kind, 1}]},
             {attribute, Anno, record, {tr, Fields}},
             parse_fun(Kind, Source)],
    {ok, Mod, Beam} = compile:forms(Forms, [binary, return_errors]),
    Beam.

purge_fun(Kind, Name) ->
    Mod = compiled_module(Kind, Name),
    code:purge(Mod),
    code:delete(Mod),
    code:purge(Mod).

%% @doc Returns traces with `#tr.data' containing any values matching the provided predicate.
%%
%% The matching values can occur in (possibly nested) tuples, maps or lists.
-spec match_data(pred_name() | pred(term()), tr()) -> boolean().
match_data(Pred, #tr{data = Data}) ->
    match_val(Pred, Data).

%% @doc Returns traces containing `DataVal' in `#tr.data'.
%%
%% `DataVal' can occur in (possibly nested) tuples, maps or lists.
-spec contains_data(term(), tr()) -> boolean().
contains_data(DataVal, #tr{data = Data}) ->
    contains_val(DataVal, Data).

%% @doc Checks if `Val' contains any values matching the predicate `Pred'.
%%
%% The matching values can occur in (possibly nested) tuples, maps or lists.
-spec match_val(pred_name() | pred(term()), term()) -> boolean().
match_val(Pred, Val) ->
    match_val_fun(pred_fun(Pred), Val).

match_val_fun(Pred, Val) ->
    case pred(Pred, Val) of
        true ->
            true;
        _ ->
            case Val of
                [_|_] ->
                    lists:any(fun(El) -> match_val_fun(Pred, El) end, Val);
                _ when is_tuple(Val) ->
                    match_val_fun(Pred, tuple_to_list(Val));
                #{} when map_size(Val) > 0 ->
                    match_val_fun(Pred, maps:to_list(Val));
                _ ->
                    false
            end
    end.

%% @doc Preview a term with a budget of at least three bytes.
%% Non-printable lists, tuples and maps expand into nested previews while the budget allows.
-spec preview_term(term(), pos_integer(), non_neg_integer(), pos_integer()) ->
    binary() | list() | tuple() | map().
preview_term(Data, Budget, _, 1) ->
    preview_data(Data, Budget);
preview_term(L = [_|_], Budget, Level, LevelsLeft) when is_integer(Budget), length(L) > 0 ->
    Length = length(L),
    Remaining = Budget - list_or_tuple_overhead(Length, Level),
    case Remaining >= Length * ?MIN_PREVIEW_BYTES andalso not io_lib:printable_list(L) of
        true -> preview_list(L, Remaining, Level + 1, LevelsLeft - 1);
        false -> preview_data(L, Budget)
    end;
preview_term({}, Budget, _, _) when is_integer(Budget), Budget > ?MIN_PREVIEW_BYTES ->
    {};
preview_term(T, Budget, Level, LevelsLeft) when is_integer(Budget), tuple_size(T) > 0 ->
    Size = tuple_size(T),
    Remaining = Budget - list_or_tuple_overhead(Size, Level),
    case Remaining >= Size * ?MIN_PREVIEW_BYTES of
        true -> preview_tuple(T, Remaining, Level + 1, LevelsLeft - 1);
        false -> preview_data(T, Budget)
    end;
preview_term(M, Budget, _, _) when is_integer(Budget), Budget >= ?MIN_PREVIEW_BYTES, map_size(M) =:= 0 ->
    #{map => []};
preview_term(M, Budget, Level, LevelsLeft) when is_integer(Budget), map_size(M) > 0 ->
    Size = map_size(M),
    Remaining = Budget - map_overhead(Size, Level),
    case Remaining >= Size * 2 * ?MIN_PREVIEW_BYTES of
        true -> preview_map(M, Remaining, Level, LevelsLeft - 1);
        false -> preview_data(M, Budget)
    end;
preview_term(Data, Budget, _, _) ->
    preview_data(Data, Budget).

preview_list(L, Budget, ElemLevel, LevelsLeft) ->
    Budgets = distribute_budget(lists:map(fun term_size/1, L), Budget),
    preview_elements(L, Budgets, ElemLevel, LevelsLeft).

preview_elements(L, Budgets, ElemLevel, LevelsLeft) ->
    [preview_term(Elem, ElemBudget, ElemLevel, LevelsLeft) || {Elem, ElemBudget} <- lists:zip(L, Budgets)].

preview_tuple(T, Budget, ElemLevel, LevelsLeft) ->
    list_to_tuple(preview_list(tuple_to_list(T), Budget, ElemLevel, LevelsLeft)).

preview_map(M, Remaining, Level, LevelsLeft) ->
    {Keys, Values} = lists:unzip(ordered_pairs(M)),
    Budgets = distribute_budget(lists:map(fun term_size/1, Keys ++ Values), Remaining),
    {KeyBudgets, ValueBudgets} = lists:split(map_size(M), Budgets),
    KeyPreviews = preview_elements(Keys, KeyBudgets, Level + 1, LevelsLeft),
    ValuePreviews = preview_elements(Values, ValueBudgets, Level + 2, LevelsLeft),
    #{map => lists:zip(KeyPreviews, ValuePreviews)}.

-define(INDENT_SIZE, 2).

%% Each element is indented one level deeper. The closing delimiter stays
%% at the current level, so the byte cost grows as O(Length * (Level + 1)).
list_or_tuple_overhead(Length, Level) when Length > 0 ->
    (Length * (Level + 1) + Level) * ?INDENT_SIZE + 2 * (Length + 1).

%% Each entry spans two lines, with the key one level deeper and the value
%% two levels deeper. The byte cost grows as O(Size * (Level + 1)).
map_overhead(Size, Level) when Size > 0 ->
    (Size * (2 * Level + 3) + Level) * ?INDENT_SIZE + 6 * Size + 3.

distribute_budget(Sizes, Budget) ->
    TotalSize = lists:sum(Sizes),
    ToDistribute = Budget - length(Sizes) * ?MIN_PREVIEW_BYTES,
    ExactParts = [Size * ToDistribute / TotalSize || Size <- Sizes],
    {Parts, _Leftover} = lists:mapfoldl(fun distribute_budget_step/2, 0.0, ExactParts),
    [Part + ?MIN_PREVIEW_BYTES || Part <- Parts].

distribute_budget_step(ExactPart, Leftover) ->
    Part = round(Leftover + ExactPart),
    {Part, Leftover + ExactPart - Part}.

term_size(Term) ->
    erlang:external_size(Term).

%% @doc Checks if the given value `DataVal' is present within `Data'.
%%
%% Returns `true' if `DataVal' is found, otherwise returns `false'.
%% `DataVal' can occur in (possibly nested) tuples, maps or lists.
-spec contains_val(T, T) -> boolean().
contains_val(DataVal, Data) ->
    match_val(fun(Val) -> Val =:= DataVal end, Data).

%% @doc Executes the function call for the provided {@link tr()} record or index.
-spec do(tr()) -> term().
do(Index) when is_integer(Index) ->
    do(lookup(Index));
do(#tr{event = call, mfa = {M, F, Arity}, data = Args}) when length(Args) =:= Arity ->
    apply(M, F, Args).

%% @doc Returns the {@link tr()} record from `tab()' for an index.
-spec lookup(index()) -> tr().
lookup(Index) when is_integer(Index) ->
    lookup(Index, #{}).

-spec lookup(index(), lookup_options()) -> tr() | map().
lookup(Index, Options) when is_integer(Index) ->
    [T] = ets:lookup(tab(Options), Index),
    format_trace(T, Options).

%% Returns the next trace after the provided index or a trace record.
-spec next(index() | tr()) -> tr().
next(Index) when is_integer(Index) ->
    next(Index, #{});
next(#tr{index = Index}) ->
    next(Index, #{}).

%% Returns the next trace after the provided index or a trace record and from the same process.
-spec seq_next(index() | tr()) -> tr().
seq_next(Index) when is_integer(Index) ->
    seq_next(lookup(Index));
seq_next(#tr{index = Index, pid = Pid}) ->
    next(Index, #{pred => fun(#tr{pid = P}) -> P =:= Pid end}).

%% @doc Returns the next trace after the provided index or a trace record.
%% The traces can be filtered by the provided predicate.
-spec next(index() | tr(), prev_next_options()) -> tr() | map().
next(Index, Options) when is_integer(Index) ->
    Pred = pred_from_options(Options),
    format_trace(next(Index, Pred, tab(Options)), Options);
next(#tr{index = Index}, Options) ->
    next(Index, Options).

-spec next(index(), pred(tr()), table()) -> tr().
next(Index, Pred, Tab) ->
    case ets:lookup(Tab, ets:next(Tab, Index)) of
        [NextT = #tr{index = NextIndex}] ->
            case pred(Pred, NextT) of
                true -> NextT;
                _ -> next(NextIndex, Pred, Tab)
            end;
        _ ->
            error(not_found, [Index, Pred, Tab])
    end.

%% Returns the previous trace before the provided index or a trace record.
-spec prev(index() | tr()) -> tr().
prev(Index) when is_integer(Index) ->
    prev(Index, #{});
prev(#tr{index = Index}) ->
    prev(Index, #{}).

%% Returns the previous trace before the provided index or a trace record and from the same process.
-spec seq_prev(index() | tr()) -> tr().
seq_prev(Index) when is_integer(Index) ->
    seq_prev(lookup(Index));
seq_prev(#tr{index = Index, pid = Pid}) ->
    prev(Index, #{pred => fun(#tr{pid = P}) -> P =:= Pid end}).

%% @doc Returns the previous trace before the provided index or a trace record.
%% The traces can be filtered by the provided predicate.
-spec prev(index() | tr(), prev_next_options()) -> tr() | map().
prev(Index, Options) when is_integer(Index) ->
    Pred = pred_from_options(Options),
    format_trace(prev(Index, Pred, tab(Options)), Options);
prev(#tr{index = Index}, Options) ->
    prev(Index, Options).

-spec prev(index(), pred(tr()), table()) -> tr().
prev(Index, Pred, Tab) ->
    case ets:lookup(Tab, ets:prev(Tab, Index)) of
        [PrevT = #tr{index = PrevIndex}] ->
            case pred(Pred, PrevT) of
                true -> PrevT;
                _ -> prev(PrevIndex, Pred, Tab)
            end;
        _ ->
            error(not_found, [Index, Pred, Tab])
    end.

-spec format_trace(tr(), lookup_options() | prev_next_options() | filter_prev_next_options() |
                         traceback_options() | range_options()) -> tr() | map().
format_trace(Trace, Options) ->
    case maps:get(trace_format, Options, record) of
        record -> Trace;
        map -> to_map(Trace);
        {preview, MaxBytes, MaxLevel} when is_integer(MaxBytes), MaxBytes >= ?MIN_PREVIEW_BYTES,
                                           is_integer(MaxLevel), MaxLevel >= 1 ->
            to_preview(Trace, MaxBytes, MaxLevel)
    end.

%% @doc Returns all module names for an application.
-spec app_modules(atom()) -> [module()].
app_modules(AppName) ->
    Path = filename:join(code:lib_dir(AppName), ebin),
    {ok, FileNames} = file:list_dir(Path),
    BeamFileNames = lists:filter(fun(Name) -> filename:extension(Name) =:= ".beam" end, FileNames),
    [list_to_atom(filename:rootname(Name)) || Name <- BeamFileNames].

%% @doc Replaces arguments with arity in an MFA tuple.
-spec mfarity(mfa() | mfargs()) -> mfa().
mfarity({M, F, A}) -> {M, F, maybe_length(A)}.

%% @doc Replaces arity with `Args' in an MFA tuple.
-spec mfargs(mfa(), list()) -> mfargs().
mfargs({M, F, Arity}, Args) when length(Args) =:= Arity -> {M, F, Args}.

%% @doc Returns human-readable timestamp according to RFC 3339.
-spec ts(tr()) -> string().
ts(#tr{ts = TS}) -> calendar:system_time_to_rfc3339(TS, [{unit, microsecond}]).

%% @doc Convert trace records to maps.
-spec to_map(tr()) -> map().
to_map(#tr{} = Tr) ->
    IndexedFields = enumerate([record | record_info(fields, tr)]),
    maps:from_list(lists:map(fun ({Index, Field}) -> {Field, element(Index, Tr)} end, IndexedFields)).

%% @doc Returns a trace map without the record tag. PIDs and the RFC 3339 timestamp
%% are UTF-8 binaries. Data is a nested term preview, wrapped in `{Class, Preview}'
%% for exceptions. Only the UTF-8 preview leaves count towards MaxBytes (minimum: 3).
-spec to_preview(tr(), pos_integer(), pos_integer()) -> map().
to_preview(#tr{} = Tr, MaxBytes, MaxLevel)
  when is_integer(MaxBytes), MaxBytes >= ?MIN_PREVIEW_BYTES, is_integer(MaxLevel), MaxLevel >= 1 ->
    #{index => Tr#tr.index,
      pid => list_to_binary(pid_to_list(Tr#tr.pid)),
      event => Tr#tr.event,
      mfa => Tr#tr.mfa,
      data => preview_trace_data(Tr, MaxBytes, MaxLevel),
      ts => list_to_binary(ts(Tr)),
      info => preview_info(Tr#tr.info)}.

-spec preview(tr() | index(), nonempty_list(pos_integer()), pos_integer(), pos_integer()) ->
    binary() | list() | tuple() | map().
preview(Index, [_ | _] = Path, MaxBytes, MaxLevel) when is_integer(Index) ->
    preview(lookup(Index), Path, MaxBytes, MaxLevel);
preview(#tr{data = Data}, [_ | _] = Path, MaxBytes, MaxLevel)
  when is_integer(MaxBytes), MaxBytes >= ?MIN_PREVIEW_BYTES, is_integer(MaxLevel), MaxLevel >= 1 ->
    preview_term(at_path(Data, Path), MaxBytes, 0, MaxLevel).

at_path(Data, []) -> Data;
at_path(T, [I | Rest]) when is_tuple(T) -> at_path(element(I, T), Rest);
at_path(L, [I | Rest]) when is_list(L) -> at_path(lists:nth(I, L), Rest);
at_path(M, [_ | _] = Path) when is_map(M) -> at_path(ordered_pairs(M), Path).

ordered_pairs(M) ->
    maps:to_list(maps:iterator(M, ordered)).

preview_info({Pid, Exists}) when is_pid(Pid) -> {list_to_binary(pid_to_list(Pid)), Exists};
preview_info(Info) -> Info.

preview_trace_data(#tr{event = exception, data = {Class, Value}}, MaxBytes, MaxLevel) when is_atom(Class) ->
    {Class, preview_term(Value, MaxBytes, 0, MaxLevel)};
preview_trace_data(#tr{event = call, data = Args}, MaxBytes, MaxLevel)
  when MaxLevel > 1, length(Args) * ?MIN_PREVIEW_BYTES =< MaxBytes ->
    preview_list(Args, MaxBytes, 0, MaxLevel - 1);
preview_trace_data(#tr{event = call, data = Args}, MaxBytes, _) ->
    case io_lib:printable_list(Args) of
        true -> limit_preview_bytes(format_preview("~lp", Args, MaxBytes), MaxBytes);
        false -> preview_data(Args, MaxBytes)
    end;
preview_trace_data(#tr{data = Data}, MaxBytes, MaxLevel) ->
    preview_term(Data, MaxBytes, 0, MaxLevel).

preview_data(Data, MaxBytes) when is_integer(MaxBytes), MaxBytes >= ?MIN_PREVIEW_BYTES ->
    Text = format_preview("~tp", Data, MaxBytes),
    %% ~tp can stop at a printable binary prefix even with budget left.
    Preview =
        if is_binary(Data), byte_size(Text) < MaxBytes, byte_size(Text) >= 5,
           binary_part(Text, byte_size(Text), -5) =:= <<"...>>">> ->
                format_preview("~lp", Data, MaxBytes);
           true -> Text
        end,
    limit_preview_bytes(Preview, MaxBytes).

format_preview(Format, Data, MaxBytes) ->
    unicode:characters_to_binary(io_lib:format(Format, [Data], [{chars_limit, MaxBytes}])).

%% chars_limit is soft. Reserve space for "..." and discard any partial UTF-8 character.
limit_preview_bytes(Bin, MaxBytes) when byte_size(Bin) =< MaxBytes ->
    Bin;
limit_preview_bytes(Bin, MaxBytes) ->
    Prefix = binary:part(Bin, 0, MaxBytes - ?MIN_PREVIEW_BYTES),
    case unicode:characters_to_binary(Prefix) of
        {incomplete, Valid, _} -> <<Valid/binary, "...">>;
        Valid -> <<Valid/binary, "...">>
    end.

enumerate(List) ->
    lists:zip(lists:seq(1, length(List)), List).

%% gen_server callbacks

%% @private
-spec init(init_options()) -> {ok, state()}.
init(Opts) ->
    process_flag(trap_exit, true),
    Tab = maps:get(tab, Opts, default_tab()),
    Limit = maps:get(limit, Opts, application:get_env(erlang_doctor, limit, infinity)),
    create_tab(Tab),
    {ok, #{tab => Tab, generation => make_ref(), limit => Limit,
           funs => #{pred => #{}, selector => #{}},
           trace => none, tracer_pid => none}}.

%% @private
-spec handle_call(any(), {pid(), any()}, state()) ->
          {reply, ok | table() | table_info() | preds() | selectors() | pred(term()) | selector(term()) |
                  {ok, table()} | {error, any()}, state()}.
handle_call({start_trace, call, Spec}, _From, State = #{trace := none, tracer_pid := none}) ->
    {reply, ok, start_trace(State, Spec)};
handle_call({start_trace, call, _Spec}, _From, State = #{trace := none}) ->
    {reply, {error, tracer_not_terminated}, State};
handle_call({start_trace, call, _Spec}, _From, State = #{}) ->
    {reply, {error, already_tracing}, State};
handle_call({stop_trace, call}, _From, State = #{trace := none}) ->
    {reply, {error, not_tracing}, State};
handle_call({stop_trace, call}, _From, State = #{trace := #{}}) ->
    {reply, ok, stop_trace(State)};
handle_call(clean, _From, State = #{tab := Tab}) ->
    ets:delete_all_objects(Tab),
    {reply, ok, State#{generation := make_ref()}};
handle_call({compile_fun, Kind, Name, _Source}, _From, State = #{funs := Funs})
  when is_map_key(Name, map_get(Kind, Funs)) ->
    {reply, {error, already_exists}, State};
handle_call({compile_fun, Kind, Name, Source}, _From, State = #{funs := Funs}) ->
    Sources = maps:get(Kind, Funs),
    try
        Mod = compiled_module(Kind, Name),
        Beam = compile_fun_module(Kind, Mod, Source),
        code:load_binary(Mod, atom_to_list(Mod) ++ ".erl", Beam)
    of
        {module, Mod} ->
            Updated = Funs#{Kind := Sources#{Name => Source}},
            {reply, fun Mod:Kind/1, State#{funs := Updated}};
        {error, _} = Error -> {reply, Error, State}
    catch
        error:Reason -> {reply, {error, Reason}, State}
    end;
handle_call({get_fun, Kind, Name}, _From, State = #{funs := Funs}) ->
    case maps:is_key(Name, maps:get(Kind, Funs)) of
        true ->
            Mod = compiled_module(Kind, Name),
            {reply, fun Mod:Kind/1, State};
        false ->
            {reply, {error, not_found}, State}
    end;
handle_call({list_funs, Kind}, _From, State = #{funs := Funs}) ->
    {reply, maps:get(Kind, Funs), State};
handle_call({delete_fun, Kind, Name}, _From, State = #{funs := Funs})
  when is_map_key(Name, map_get(Kind, Funs)) ->
    purge_fun(Kind, Name),
    Sources = maps:remove(Name, maps:get(Kind, Funs)),
    {reply, ok, State#{funs := Funs#{Kind := Sources}}};
handle_call({delete_fun, _Kind, _Name}, _From, State) ->
    {reply, {error, not_found}, State};
handle_call({dump, File}, _From, State = #{tab := Tab}) ->
    Reply = ets:tab2file(Tab, File),
    {reply, Reply, State};
handle_call({load, File}, _From, State) ->
    Tab = maps:get(tab, State),
    Reply = case {ets:info(Tab, id), ets:info(Tab, size)} of
        {undefined, _} ->
            ets:file2tab(File);
        {_, 0} ->
            ets:delete(Tab),
            ets:file2tab(File);
        _ ->
            {error, {non_empty_trace_table, Tab}}
    end,
    NewState = case Reply of
                   {ok, NewTab} -> State#{tab := NewTab, generation := make_ref()};
                   _ -> State
               end,
    {reply, Reply, NewState};
handle_call(get_tab, _From, State = #{tab := Tab}) ->
    {reply, Tab, State};
handle_call(table_info, _From, State = #{tab := Tab, generation := Gen}) ->
    {reply, #{tab => Tab, generation => Gen, next_index => index(Tab)}, State};
handle_call({set_tab, NewTab}, _From, State = #{tab := Tab}) ->
    case ets:info(NewTab) of
        undefined -> create_tab(NewTab);
        [_|_] -> ok
    end,
    NewState = case NewTab of
                   Tab -> State;
                   _ -> State#{tab := NewTab, generation := make_ref()}
               end,
    {reply, ok, NewState};
handle_call(Req, From, State) ->
    logger:error("Unexpected call ~p from ~p.", [Req, From]),
    {reply, ok, State}.

%% @private
-spec handle_cast(any(), state()) -> {noreply, state()}.
handle_cast(Msg, State) ->
    logger:error("Unexpected message ~p.", [Msg]),
    {noreply, State}.

%% @private
-spec handle_info(any(), state()) -> {noreply, state()}.
handle_info({'EXIT', TracerPid, Reason}, State = #{tracer_pid := TracerPid}) ->
    logger:warning("Tracer process ~p exited with reason ~p.", [TracerPid, Reason]),
    {noreply, disable_trace_patterns(State#{tracer_pid := none})};
handle_info(Msg, State) ->
    logger:error("Unexpected message ~p.", [Msg]),
    {noreply, State}.

%% @private
-spec terminate(any(), state()) -> ok.
terminate(_Reason, State = #{funs := Funs}) ->
    try stop_trace(State)
    after
        maps:foreach(fun(Kind, Sources) ->
            maps:foreach(fun(Name, _) -> purge_fun(Kind, Name) end, Sources)
        end, Funs)
    end,
    ok.

%% @private
-spec code_change(any(), state(), any()) -> {ok, state()}.
code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% Internal functions
%%-------------------

create_tab(Tab) ->
    ets:new(Tab, [named_table, public, ordered_set, {keypos, 2}]).

select(_MS, _DataVal, DataAcc, '$end_of_table') ->
    lists:append(lists:reverse(DataAcc));
select(MS, DataVal, DataAcc, {Matched, Cont}) ->
    Filtered = lists:filter(fun(T) -> contains_data(DataVal, T) end, Matched),
    SelectRes = ets:select(Cont),
    select(MS, DataVal, [Filtered | DataAcc], SelectRes).

filter_trace(F, T, State) ->
    case pred(F, T) of
        true -> [T | State];
        _ -> State
    end.

index(Tab) ->
    case ets:last(Tab) of
        I when is_integer(I) -> I + 1;
        _ -> 1
    end.

-spec start_trace(state(), trace_spec()) -> state().
start_trace(State, Spec = #{modules := ModSpecs, pids := Pids}) ->
    TracerPid = spawn_link(fun() -> start_tracer_loop(State, Spec) end),
    [enable_trace_pattern(ModSpec) || ModSpec <- ModSpecs],
    set_tracing(Pids, true, trace_flags(TracerPid, Spec)),
    State#{trace := Spec, tracer_pid := TracerPid}.

-spec stop_trace(state()) -> state().
stop_trace(State) ->
    disable_trace_patterns(shut_down_tracer(State)).

-spec shut_down_tracer(state()) -> state().
shut_down_tracer(State = #{tracer_pid := none}) ->
    State;
shut_down_tracer(State = #{tracer_pid := TracerPid}) ->
    exit(TracerPid, shutdown),
    receive
        {'EXIT', TracerPid, Reason} ->
            handle_tracer_exit(TracerPid, Reason),
            State#{tracer_pid := none}
    after 1000 ->
            logger:warning("Timeout when waiting for tracer process ~p to terminate.", [TracerPid]),
            State
    end.

-spec disable_trace_patterns(state()) -> state().
disable_trace_patterns(State = #{trace := none}) ->
    State;
disable_trace_patterns(State = #{trace := #{modules := ModSpecs}}) ->
    [disable_trace_pattern(ModSpec) || ModSpec <- ModSpecs],
    State#{trace := none}.

handle_tracer_exit(_TracerPid, shutdown) ->
    ok;
handle_tracer_exit(TracerPid, Reason) ->
    logger:error("Tracer process ~p exited with reason ~p.", [TracerPid, Reason]).

-spec trace_flags(pid(), trace_spec()) -> erlang_trace_flags().
trace_flags(TracerPid, Spec) ->
    [{tracer, TracerPid} | basic_trace_flags()] ++ msg_trace_flags(Spec) ++ process_trace_flags(Spec).

-spec msg_trace_flags(trace_spec()) -> erlang_trace_flags().
msg_trace_flags(#{msg := all}) -> [send, 'receive'];
msg_trace_flags(#{msg := send}) -> [send];
msg_trace_flags(#{msg := recv}) -> ['receive'];
msg_trace_flags(#{msg := none}) -> [].

basic_trace_flags() -> [call, timestamp].

process_trace_flags(#{new_children := all}) -> [set_on_spawn];
process_trace_flags(#{new_children := first}) -> [set_on_first_spawn];
process_trace_flags(#{new_children := none}) -> [].

-spec set_tracing(pids(), boolean(), erlang_trace_flags()) -> ok.
set_tracing(all, How, FlagList) ->
    erlang:trace(all, How, FlagList),
    ok;
set_tracing(Pids, How, FlagList) when is_list(Pids) ->
    [trace_pid(Pid, How, FlagList) || Pid <- Pids],
    ok.

trace_pid(Pid, How, FlagList) when is_pid(Pid) ->
    try
        erlang:trace(Pid, How, FlagList)
    catch Class:Reason ->
            logger:warning("Could not switch tracing to ~p for pid ~p, ~p:~p",
                           [How, Pid, Class, Reason])
    end.

-spec setup_msg_tracing(trace_spec()) -> traced_pids_tab().
setup_msg_tracing(#{msg := none}) ->
    none;
setup_msg_tracing(#{msg := _, msg_trigger := Trigger}) ->
    case Trigger of
        after_traced_call -> ets:new(traced_pids, []);
        always -> none
    end.

enable_trace_pattern(ModSpec) ->
    {MFA = {M, _, _}, Opts} = trace_pattern_and_opts(ModSpec),
    {module, _} = code:ensure_loaded(M),
    erlang:trace_pattern(MFA, [{'_', [], [{exception_trace}]}], Opts).

disable_trace_pattern(Mod) ->
    {MFA, Opts} = trace_pattern_and_opts(Mod),
    erlang:trace_pattern(MFA, false, Opts).

trace_pattern_and_opts(Mod) when is_atom(Mod) -> trace_pattern_and_opts({Mod, '_', '_'});
trace_pattern_and_opts({_, _, _} = MFA) -> {MFA, [local, call_time]};
trace_pattern_and_opts({Mod, Opts}) when is_atom(Mod) -> {{Mod, '_', '_'}, Opts};
trace_pattern_and_opts({{_M, _F, _A} = MFA, Opts}) -> {MFA, Opts}.

-spec start_tracer_loop(state(), trace_spec()) -> no_return().
start_tracer_loop(#{tab := Tab, limit := Limit}, Spec) ->
    PidsTab = setup_msg_tracing(Spec),
    loop(Tab, index(Tab), Limit, PidsTab).

-spec loop(table(), index(), limit(), traced_pids_tab()) -> no_return().
loop(_Tab, Index, Limit, _PidsTab) when Index > Limit ->
    logger:warning("Reached trace limit ~p, stopping the tracer.", [Limit]),
    exit(shutdown);
loop(Tab, Index, Limit, PidsTab) ->
    receive
        Msg ->
            case handle_trace(Msg, Index, PidsTab) of
                skip ->
                    loop(Tab, Index, Limit, PidsTab);
                Tr ->
                    ets:insert(Tab, Tr),
                    loop(Tab, Index + 1, Limit, PidsTab)
            end
    end.

-spec handle_trace(term(), index(), traced_pids_tab()) -> tr() | skip.
handle_trace({trace_ts, Pid, call, MFA = {_, _, Args}, TS}, Index, PidsTab) ->
    case are_messages_skipped(Pid, PidsTab) of
        true -> stop_skipping_messages(Pid, PidsTab);
        false -> ok
    end,
    #tr{index = Index, pid = Pid, event = call, mfa = mfarity(MFA), data = Args,
        ts = usec_from_now(TS)};
handle_trace({trace_ts, Pid, return_from, MFArity, Res, TS}, Index, _PidsTab) ->
    #tr{index = Index, pid = Pid, event = return, mfa = MFArity, data = Res,
        ts = usec_from_now(TS)};
handle_trace({trace_ts, Pid, exception_from, MFArity, {Class, Value}, TS}, Index, _PidsTab) ->
    #tr{index = Index, pid = Pid, event = exception, mfa = MFArity, data = {Class, Value},
        ts = usec_from_now(TS)};
handle_trace({trace_ts, Pid, Event, Msg, To, TS}, Index, PidsTab)
  when Event =:= send orelse Event =:= send_to_non_existing_process ->
    case are_messages_skipped(Pid, PidsTab) of
        true -> skip;
        false -> #tr{index = Index, pid = Pid, event = send, data = Msg, ts = usec_from_now(TS),
                     info = {To, Event =:= send}}
    end;
handle_trace({trace_ts, Pid, 'receive', Msg, TS}, Index, PidsTab) ->
    case are_messages_skipped(Pid, PidsTab) of
        true -> skip;
        false -> #tr{index = Index, pid = Pid, event = recv, data = Msg, ts = usec_from_now(TS)}
    end;
handle_trace(Trace, _Index, _State) ->
    logger:error("Tracer process received unexpected message ~p.", [Trace]),
    skip.

are_messages_skipped(_Pid, none) ->
    false;
are_messages_skipped(Pid, PidsTab) ->
    ets:lookup(PidsTab, Pid) =:= [].

stop_skipping_messages(Pid, PidsTab) ->
    ets:insert(PidsTab, {Pid}).

%% Filter tracebacks

collect_tb_calls(T, Tab, Options) ->
    Iter0 = {Tab, T#tr.index, desc},
    Iter = case T#tr.event of
               call -> Iter0;
               _ -> fold_next(Iter0)
           end,
    State = #{iter => Iter, pid => T#tr.pid, depth => 0, acc_depth => 0, calls => []},
    Step = fun(Tr, S) -> traceback_step(Tr, Options, S) end,
    F = fun(S) -> fold_step(Step, S) end,
    fold(F, State).

traceback_step(#tr{pid = P}, _, State = #{pid := Pid}) when P =/= Pid ->
    {continue, State};
traceback_step(T = #tr{event = call}, Options, State = #{depth := Depth, acc_depth := Depth, calls := Acc}) ->
    Calls = case Options of
                #{format := root} -> [T];
                #{format := list} -> [format_trace(T, Options) | Acc]
            end,
    NewDepth = update_depth(Depth, call),
    NewState = State#{depth := NewDepth, acc_depth := NewDepth, calls := Calls},
    case Options of
        #{max_depth := NewDepth} -> {stop, NewState};
        _ -> {continue, NewState}
    end;
traceback_step(#tr{event = Event}, _, State = #{depth := Depth}) ->
    {continue, State#{depth := update_depth(Depth, Event)}}.

-spec tb_step(pred(tr()), tr(), fold_state()) -> fold_continuation().
tb_step(_PredF, _T, State = #{count := Limit, limit := Limit}) ->
    {stop, State};
tb_step(PredF, T = #tr{pid = Pid, event = Event},
        State = #{tbs := TBs, call_stacks := CallStacks, output := Output, format := Format,
                  count := Count}) ->
    CallStack = maps:get(Pid, CallStacks, []),
    NewStack = update_call_stack(T, CallStack),
    NewState = State#{call_stacks := CallStacks#{Pid => NewStack}},
    case pred(PredF, T) of
        true ->
            TB = if Event =:= call -> NewStack;
                    ?is_return(Event) orelse ?is_msg(Event) -> CallStack
                 end,
            {continue,
             NewState#{tbs := add_tb(lists:reverse(TB), TBs, Output, Format),
                       count := Count + 1}};
        _ ->
            {continue, NewState}
    end.

-spec update_call_stack(tr(), [tr()]) -> [tr()].
update_call_stack(T = #tr{event = call}, Stack) -> [T|Stack];
update_call_stack(#tr{event = Event, mfa = MFArity}, [#tr{mfa = MFArity} | Stack])
  when ?is_return(Event) ->
    Stack;
update_call_stack(#tr{event = Event, mfa = {M, F, Arity}}, Stack) when ?is_return(Event) ->
    logger:warning("Found a return trace from ~p:~p/~p without a call trace", [M, F, Arity]),
    Stack;
update_call_stack(#tr{event = Event}, Stack) when ?is_msg(Event) ->
    Stack.

-spec add_tb([tr()], tb_acc(), tb_output(), tb_format()) -> tb_acc().
add_tb(TB, TBs, all, list) -> [TB | TBs]; %% The only case which uses a list of TBs
add_tb([], _Tree, shortest, _) -> []; %% Other cases use a tree
add_tb([], Tree, Output, _Format) when Output =:= longest;
                                       Output =:= all -> Tree;
add_tb([Call | Rest], Tree, Output, Format) ->
    case lists:keyfind(Call, 1, Tree) of
        {Call, []} when Output =:= shortest ->
            Tree;
        {Call, SubTree} ->
            lists:keyreplace(Call, 1, Tree, {Call, add_tb(Rest, SubTree, Output, Format)});
        false ->
            [{Call, add_tb(Rest, [], Output, Format)} | Tree]
    end.

-spec finalize_tracebacks(tb_acc(), tb_output(), tb_format(), tb_options()) ->
          tb_tree() | [[tr()]].
finalize_tracebacks(TBs, all, list, Options) ->
    reorder_tb(lists:reverse(TBs), maps:get(order, Options, top_down));
finalize_tracebacks(TBs, _, list, Options) ->
    reorder_tb(tree_to_list(TBs), maps:get(order, Options, top_down));
finalize_tracebacks(TBs, _, root, _Options) ->
    lists:map(fun({T, _}) -> T end, lists:reverse(TBs));
finalize_tracebacks(TBs, _, tree, _Options) ->
    finalize_tree(TBs).

-spec reorder_tb([[tr()]], tb_order()) -> [[tr()]].
reorder_tb(TBs, top_down) -> [lists:reverse(TB) || TB <- TBs];
reorder_tb(TBs, bottom_up) -> TBs.

-spec tree_to_list(tb_acc_tree()) -> [[tr()]].
tree_to_list(Tree) ->
    lists:foldl(fun({K, []}, Res) -> [[K] | Res];
                   ({K, V}, Res) -> [[K | Rest] || Rest <- tree_to_list(V)] ++ Res
                end, [], Tree).

%% Reverse order and simplify leaf nodes
-spec finalize_tree(tb_acc_tree()) -> [tb_tree()].
finalize_tree(Tree) ->
    lists:foldl(fun({K, []}, Res) -> [K | Res];
                   ({K, V}, Res) -> [{K, finalize_tree(V)} | Res]
                end, [], Tree).

%% Filter ranges

single_range_step(#tr{pid = P}, _, State = #{pid := Pid}) when P =/= Pid ->
    {continue, State};
single_range_step(T = #tr{event = Event}, Options, State = #{depth := Depth, count := N, traces := Traces}) ->
    NewState = case is_trace_in_range(T, Options, State) of
                   true -> State#{count := N + 1, traces := [format_trace(T, Options) | Traces]};
                   false -> State
               end,
    apply_range_limits(Options, NewState#{depth := update_depth(Depth, Event)}).

is_trace_in_range(#tr{event = Event}, #{max_depth := MaxDepth}, #{depth := Depth}) ->
    Depth < MaxDepth orelse (Depth =:= MaxDepth andalso ?is_return(Event)).

apply_range_limits(_, State = #{depth := 0}) -> {stop, State};
apply_range_limits(#{max_traces := N}, State = #{count := N}) -> {stop, State};
apply_range_limits(_, State) -> {continue, State}.

range_result(#{depth := Depth, traces := Traces}, #{output := Output})
  when Output =:= all;
       Output =:= complete, Depth =:= 0;
       Output =:= incomplete, Depth > 0 ->
    lists:reverse(Traces).

range_step(PredF, T = #tr{pid = Pid}, State = #{traces := Traces, pid_states := States, max_depth := MaxDepth}) ->
    PidState = maps:get(Pid, States, no_state),
    case filter_range(PredF, T, PidState, MaxDepth) of
        {complete, Trace} -> State#{traces := [Trace | Traces], pid_states := maps:remove(Pid, States)};
        {incomplete, NewPidState} -> State#{pid_states := States#{Pid => NewPidState}};
        none -> State
    end.

filter_range(_PredF, T = #tr{event = call}, State = #{depth := Depth, trace := Trace}, MaxDepth)
  when Depth < MaxDepth ->
    {incomplete, State#{depth => Depth + 1, trace => [T|Trace]}};
filter_range(_PredF, #tr{event = call}, State = #{depth := Depth, trace := Trace}, _) ->
    {incomplete, State#{depth => Depth + 1, trace => Trace}};
filter_range(PredF, T = #tr{event = call}, no_state, _) ->
    case pred(PredF, T) of
        true -> {incomplete, #{depth => 1, trace => [T]}};
        _ -> none
    end;
filter_range(_PredF, T = #tr{event = Event}, #{depth := 1, trace := Trace}, _) when ?is_return(Event) ->
    {complete, lists:reverse([T|Trace])};
filter_range(_PredF, T = #tr{event = Event}, State = #{depth := Depth, trace := Trace}, MaxDepth)
  when ?is_return(Event), Depth =< MaxDepth ->
    {incomplete, State#{depth => Depth - 1, trace => [T|Trace]}};
filter_range(_PredF, #tr{event = Event}, State = #{depth := Depth, trace := Trace}, _) when ?is_return(Event) ->
    {incomplete, State#{depth => Depth - 1, trace => Trace}};
filter_range(_PredF, #tr{event = Event}, no_state, _) when ?is_return(Event) ->
    none;
filter_range(_PrefF, T = #tr{event = Event}, State = #{depth := Depth, trace := Trace}, MaxDepth)
  when Depth < MaxDepth, ?is_msg(Event) ->
    {incomplete, State#{depth => Depth, trace => [T|Trace]}};
filter_range(_PrefF, #tr{event = Event}, _State, _MaxDepth) when ?is_msg(Event) ->
    none.

%% Call stat

-spec sort_call_stat(call_stat_field(), call_stat_result(Key)) ->
    [{Key, call_count(), acc_time(), own_time()}].
sort_call_stat(SortBy, MapStat) ->
    Rows = [{Key, Count, AccTime, OwnTime} || {Key, {Count, AccTime, OwnTime}} <- maps:to_list(MapStat)],
    lists:keysort(sort_by_pos(SortBy), Rows).

-spec sort_by_pos(call_stat_field()) -> 2 | 3 | 4.
sort_by_pos(count) -> 2;
sort_by_pos(acc_time) -> 3;
sort_by_pos(own_time) -> 4.

-spec call_stat_step(selector(Key), tr(), call_stat_state(Key)) -> call_stat_state(Key).
call_stat_step(_KeyF, #tr{event = Event}, State) when ?is_msg(Event) ->
    State;
call_stat_step(KeyF, Tr = #tr{pid = Pid}, {ProcessStates, Stat, all}) ->
    PidState = {_LastTr, Stack, Depths} = maps:get(Pid, ProcessStates, {no_tr, [], #{}}),
    Key = get_key(KeyF, Stack, Tr),
    NewStack = update_stack(Key, Stack, Tr),
    NewDepths = update_depth(Depths, Tr, Key),
    ProcessStates1 = ProcessStates#{Pid => {Tr, NewStack, NewDepths}},
    Stat1 = update_stat(Stat, Tr, Key, PidState),
    {ProcessStates1, Stat1, all};
call_stat_step(KeyF, Tr = #tr{pid = Pid}, {ProcessStates, Stat, Filter}) ->
    {LastTr, Stack, KeyTimes} = maps:get(Pid, ProcessStates, {no_tr, [], #{}}),
    Key = get_key_filtered(KeyF, Stack, Tr),
    {NewStack, OwnTime} = update_stack(Key, Stack, Tr, LastTr),
    {NewKeyTimes, AccTime} = update_key_times(KeyTimes, Tr, Key, Filter),
    ProcessStates1 = ProcessStates#{Pid => {Tr, NewStack, NewKeyTimes}},
    Stat1 = update_stat(Stat, Tr, Key, AccTime, OwnTime, Filter),
    {ProcessStates1, Stat1, Filter}.

%% Call stat operations: all

-spec get_key(selector(Key), [Key | no_key], tr()) -> Key | no_key.
get_key(KeyF, _Stack, T = #tr{event = call}) ->
    try KeyF(T) catch _:_ -> no_key end;
get_key(_KeyF, [Key | _], #tr{event = Event}) when ?is_return(Event) ->
    Key;
get_key(_, [], #tr{event = Event, mfa = MFA}) when ?is_return(Event) ->
    {M, F, A} = mfarity(MFA),
    logger:warning("Found a return trace from ~p:~p/~p without a call trace", [M, F, A]),
    no_key.

-spec update_stack(Key | no_key, [Key | no_key], tr()) -> [Key | no_key].
update_stack(Key, Stack, #tr{event = call}) ->
    [Key | Stack];
update_stack(_, [_ | Rest], #tr{event = Event}) when ?is_return(Event) ->
    Rest;
update_stack(_, [], #tr{event = Event}) when ?is_return(Event) ->
    [].

%% Track the start time and depth per key to avoid counting recursive calls' time twice.
-spec update_depth(call_depths(Key), tr(), Key | no_key) -> call_depths(Key).
update_depth(Depths, _, no_key) ->
    Depths;
update_depth(Depths, #tr{event = call, ts = TS}, Key) ->
    case Depths of
        #{Key := {StartTS, Depth}} -> Depths#{Key := {StartTS, Depth + 1}};
        _ -> Depths#{Key => {TS, 1}}
    end;
update_depth(Depths, #tr{event = Event}, Key) when ?is_return(Event) ->
    case Depths of
        #{Key := {_, 1}} -> maps:remove(Key, Depths);
        #{Key := {StartTS, Depth}} -> Depths#{Key := {StartTS, Depth - 1}}
    end.

-spec update_stat(call_stat_result(Key), tr(), Key | no_key, call_stat_pid_all(Key)) ->
    call_stat_result(Key).
update_stat(Stat, Tr, Key, {LastTr, Stack, Depths}) ->
    Stat1 = case Stack of
                [OwnKey | _] when OwnKey =/= no_key ->
                    update_own_time(OwnKey, Tr#tr.ts - LastTr#tr.ts, Stat);
                _ -> Stat
            end,
    case {Tr#tr.event, Depths} of
        {call, _} when Key =/= no_key ->
            update_count(Key, Stat1);
        {Event, #{Key := {StartTS, 1}}} when ?is_return(Event) ->
            update_acc_time(Key, Tr#tr.ts - StartTS, Stat1);
        _ -> Stat1
    end.

-spec add_unfinished_time(pid(), call_stat_pid_all(Key), call_stat_result(Key)) ->
          call_stat_result(Key).
add_unfinished_time(_Pid, {#tr{ts = LastTS}, _Stack, Depths}, Stat) ->
    maps:fold(fun(Key, {StartTS, _Depth}, Acc) -> update_acc_time(Key, LastTS - StartTS, Acc) end,
              Stat, Depths).

%% Call stat operations: filtered

-spec get_key_filtered(selector(Key), [no_key | {Key, own_time()}], tr()) -> Key | no_key.
get_key_filtered(KeyF, _Stack, T = #tr{event = call}) ->
    try KeyF(T) catch _:_ -> no_key end;
get_key_filtered(_KeyF, [no_key | _], #tr{event = Event}) when ?is_return(Event) ->
    no_key;
get_key_filtered(_KeyF, [{Key, _OwnTime} | _], #tr{event = Event}) when ?is_return(Event) ->
    Key;
get_key_filtered(_, [], #tr{event = Event, mfa = MFA}) when ?is_return(Event) ->
    {M, F, A} = mfarity(MFA),
    logger:warning("Found a return trace from ~p:~p/~p without a call trace", [M, F, A]),
    no_key.

-spec update_stack(Key | no_key, [no_key | {Key, own_time()}], tr(), tr() | no_tr) ->
    {[no_key | {Key, own_time()}], own_time()}.
update_stack(Key, Stack, T = #tr{event = call}, LastTr) ->
    NewStack = case Stack of
                   [{ParentKey, OwnTime} | Rest] ->
                       [{ParentKey, OwnTime + T#tr.ts - LastTr#tr.ts} | Rest];
                   _ -> Stack
               end,
    case Key of
        no_key -> {[no_key | NewStack], 0};
        _ -> {[{Key, 0} | NewStack], 0}
    end;
update_stack(_Key, [no_key | Rest], #tr{event = Event}, _LastTr)
  when ?is_return(Event) ->
    {Rest, 0};
update_stack(_Key, [{_, OwnTime} | Rest], #tr{event = Event, ts = TS}, #tr{ts = LastTS})
  when ?is_return(Event) ->
    {Rest, OwnTime + TS - LastTS};
update_stack(_, [], #tr{event = Event}, _) when ?is_return(Event) ->
    {[], 0}.

%% Each key has a stack of {StartTS, KeyTime} entries for this process.
%% KeyTime is the duration already reported for matching descendants of the same key.
-spec update_key_times(#{Key => [{integer(), acc_time()}]}, tr(), Key | no_key,
                       complete | return | exception) ->
    {#{Key => [{integer(), acc_time()}]}, acc_time()}.
update_key_times(KeyTimes, _, no_key, _) ->
    {KeyTimes, 0};
update_key_times(KeyTimes, #tr{event = call, ts = TS}, Key, _) ->
    Entries = maps:get(Key, KeyTimes, []),
    {KeyTimes#{Key => [{TS, 0} | Entries]}, 0};
update_key_times(KeyTimes, #tr{event = Event, ts = TS}, Key, Filter) when ?is_return(Event) ->
    [{StartTS, KeyTime} | Rest] = maps:get(Key, KeyTimes),
    Duration = TS - StartTS,
    {KTDelta, AccTimeDelta} = case Filter =:= complete orelse Filter =:= Event of
                                  true -> {Duration, Duration - KeyTime};
                                  false -> {KeyTime, 0}
                              end,
    NewKeyTimes = case Rest of
                      [{ParentTS, ParentKT} | Tail] ->
                          KeyTimes#{Key => [{ParentTS, ParentKT + KTDelta} | Tail]};
                      [] ->
                          maps:remove(Key, KeyTimes)
                  end,
    {NewKeyTimes, AccTimeDelta}.

-spec update_stat(call_stat_result(Key), tr(), Key | no_key, acc_time(), own_time(),
                  complete | return | exception) -> call_stat_result(Key).
update_stat(Stat, #tr{event = Event}, Key, AccTime, OwnTime, Filter)
  when Key =/= no_key, ?is_return(Event), Filter =:= complete orelse Filter =:= Event ->
    Stat1 = update_acc_time(Key, AccTime, Stat),
    Stat2 = update_own_time(Key, OwnTime, Stat1),
    update_count(Key, Stat2);
update_stat(Stat, _Tr, _Key, _AccTime, _OwnTime, _Filter) ->
    Stat.

-spec update_count(Key, call_stat_result(Key)) -> call_stat_result(Key).
update_count(Key, Stat) ->
    {Count, AccTime, OwnTime} = maps:get(Key, Stat, {0, 0, 0}),
    Stat#{Key => {Count + 1, AccTime, OwnTime}}.

-spec update_acc_time(Key, acc_time(), call_stat_result(Key)) -> call_stat_result(Key).
update_acc_time(_, 0, Stat) ->
    Stat;
update_acc_time(Key, Delta, Stat) ->
    {Count, AccTime, OwnTime} = maps:get(Key, Stat, {0, 0, 0}),
    Stat#{Key => {Count, AccTime + Delta, OwnTime}}.

-spec update_own_time(Key, own_time(), call_stat_result(Key)) -> call_stat_result(Key).
update_own_time(_, 0, Stat) ->
    Stat;
update_own_time(Key, Delta, Stat) ->
    {Count, AccTime, OwnTime} = maps:get(Key, Stat, {0, 0, 0}),
    Stat#{Key => {Count, AccTime, OwnTime + Delta}}.

%% Call tree statistics for redundancy check

%% @private
-spec call_tree_stat() -> ets:tid().
call_tree_stat() ->
    call_tree_stat(#{}).

%% @private
-spec call_tree_stat(call_tree_stat_options()) -> ets:tid().
call_tree_stat(Options) when is_map(Options) ->
    TraceTab = tab(Options),
    CallTreeTab = ets:new(call_tree_stat, [public, {keypos, 3}]),
    InitialState = #{pid_states => #{}, tab => CallTreeTab},
    foldl(fun(T, S) -> call_tree_stat_step(T, S) end, InitialState, TraceTab),
    CallTreeTab.

-spec call_tree_stat_step(tr(), call_tree_stat_state()) -> call_tree_stat_state().
call_tree_stat_step(#tr{event = Event}, State) when ?is_msg(Event) ->
    State;
call_tree_stat_step(Tr = #tr{pid = Pid, ts = TS}, State = #{pid_states := PidStates, tab := TreeTab}) ->
    PidState = maps:get(Pid, PidStates, []),
    Item = simplify_trace_item(Tr),
    {Status, NewPidState} = update_call_trees(Item, TS, PidState),
    case Status of
        {new_node, CallTS} ->
            insert_call_tree(hd(NewPidState), TS - CallTS, TreeTab);
        no_new_nodes ->
            ok
    end,
    NewPidStates = PidStates#{Pid => NewPidState},
    State#{pid_states => NewPidStates}.

-spec simplify_trace_item(tr()) -> simple_tr().
simplify_trace_item(#tr{event = call, mfa = MFA, data = Args}) ->
    {call, mfargs(MFA, Args)};
simplify_trace_item(#tr{event = return, data = Value}) ->
    {return, Value};
simplify_trace_item(#tr{event = exception, data = Value}) ->
    {exception, Value}.

-spec update_call_trees(simple_tr(), integer(), pid_call_state()) ->
          {no_new_nodes | {new_node, integer()}, pid_call_state()}.
update_call_trees(Item = {call, _}, TS, PidState) ->
    {no_new_nodes, [{Item, TS} | PidState]};
update_call_trees(Item, _TS, PidState) ->
    {CallTS, NewPidState} = build_node(PidState, #node{result = Item}),
    {{new_node, CallTS}, NewPidState}.

-spec build_node(pid_call_state(), tree()) -> {integer(), pid_call_state()}.
build_node([Child = #node{} | State], Node = #node{children = Children}) ->
    build_node(State, Node#node{children = [Child | Children]});
build_node([{Call, CallTS} | State], Node) ->
    {call, {M, F, Args}} = Call,
    FinalNode = Node#node{module = M, function = F, args = Args},
    {CallTS, [FinalNode | State]}.

-spec insert_call_tree(tree(), acc_time(), ets:tid()) -> true.
insert_call_tree(CallTree, Time, TreeTab) ->
    TreeItem = case ets:lookup(TreeTab, CallTree) of
                [] -> {Time, 1, CallTree};
                [{PrevTime, Count, _}] -> {PrevTime + Time, Count + 1, CallTree}
            end,
    ets:insert(TreeTab, TreeItem).

-spec reduce_call_trees(ets:tid()) -> true.
reduce_call_trees(TreeTab) ->
    ets:foldl(fun reduce_tree_item/2, TreeTab, TreeTab).

-spec reduce_tree_item(tree_item(), ets:tid()) -> ok.
reduce_tree_item({_, Count, #node{children = Children}}, TreeTab) ->
    [reduce_subtree(Child, Count, TreeTab) || Child <- Children],
    TreeTab.

-spec reduce_subtree(tree(), call_tree_count(), ets:tid()) -> any().
reduce_subtree(Node, Count, TreeTab) ->
    case ets:lookup(TreeTab, Node) of
        [{_, Count, _} = Item] ->
            reduce_tree_item(Item, TreeTab),
            ets:delete(TreeTab, Node);
        [{_, OtherCount, _}] when OtherCount > Count  ->
            has_more_callers;
        [] ->
            already_deleted
    end.

%% @doc Returns statistics of repeated function call trees that took most time.
%%
%% @see top_call_trees/1
-spec top_call_trees() -> [tree_item()].
top_call_trees() ->
    top_call_trees(#{}).

%% @doc Returns statistics of repeated function call trees that took most time.
%%
%% Two call trees repeat if they contain the same function calls and returns
%% in the same order taking the same arguments and returning the same values, respectively.
%% The results are sorted according to accumulated time.
-spec top_call_trees(top_call_trees_options()) -> [tree_item()].
top_call_trees(Options) when is_map(Options) ->
    TreeTab = call_tree_stat(),
    case maps:get(output, Options, reduced) of
        reduced -> reduce_call_trees(TreeTab);
        complete -> ok
    end,
    TopTrees = top_call_trees(TreeTab, Options),
    ets:delete(TreeTab),
    TopTrees.

%% @private
-spec top_call_trees(ets:tid(), top_call_trees_options()) -> [tree_item()].
top_call_trees(TreeTab, Options) ->
    MaxSize = maps:get(max_size, Options, 10),
    MinCount = maps:get(min_count, Options, 2),
    MinTime = maps:get(min_time, Options, 0),
    Set = ets:foldl(fun(TreeItem = {Time, Count, _}, T) when Count >= MinCount, Time >= MinTime ->
                            insert_top_call_trees_item(TreeItem, T, MaxSize);
                       (_, T) ->
                            T
                    end, gb_sets:empty(), TreeTab),
    lists:reverse(lists:sort(gb_sets:to_list(Set))).

-spec insert_top_call_trees_item(tree_item(), gb_sets:set(tree_item()), pos_integer()) ->
          gb_sets:set(tree_item()).
insert_top_call_trees_item(TreeItem, Set, MaxSize) ->
    NewSet = gb_sets:add(TreeItem, Set),
    case gb_sets:size(NewSet) of
        N when N =< MaxSize ->
            NewSet;
        N when N =:= MaxSize + 1 ->
            {_, ReducedSet} = gb_sets:take_smallest(NewSet),
            ReducedSet
    end.

%% Helpers

tab(#{tab := Tab}) -> Tab;
tab(#{}) -> tab().

default_tab() ->
    trace.

lookup_trace(T = #tr{index = Index}, Tab) ->
    T = lookup(Index, #{tab => Tab});
lookup_trace(Index, Tab) when is_integer(Index) ->
    lookup(Index, #{tab => Tab}).

update_depth(Depth, call) -> Depth + 1;
update_depth(Depth, Event) when ?is_return(Event) -> Depth - 1;
update_depth(Depth, Event) when ?is_msg(Event) -> Depth.

foldl(F, InitialState, List) when is_list(List) -> lists:foldl(F, InitialState, List);
foldl(F, InitialState, Tab) -> ets:foldl(F, InitialState, Tab).

-spec fold(fun((fold_state()) -> fold_continuation()), fold_state()) -> fold_state().
fold(F, State) ->
    case F(State) of
        {continue, NewState} ->
            fold(F, NewState);
        {stop, FinalState} ->
            FinalState
    end.

-spec fold_init(tr_source()) -> fold_iterator().
fold_init(List) when is_list(List) -> List;
fold_init(Tab) -> {Tab, ets:first(Tab), asc}.

-spec fold_next(fold_iterator()) -> fold_iterator().
fold_next([_ | Rest]) ->
    Rest;
fold_next({Tab, Index, asc}) ->
    {Tab, ets:next(Tab, Index), asc};
fold_next({Tab, Index, desc}) ->
    {Tab, ets:prev(Tab, Index), desc}.

-spec fold_lookup(fold_iterator()) -> [tr()].
fold_lookup([]) -> [];
fold_lookup([T | _]) -> [T];
fold_lookup({Tab, Index, _}) -> ets:lookup(Tab, Index).

-spec fold_step(fun((tr(), fold_state()) -> fold_continuation()), fold_state()) -> fold_continuation().
fold_step(F, State = #{iter := Iter}) ->
    case fold_lookup(Iter) of
        [T] ->
            case F(T, State) of
                {continue, S} -> {continue, S#{iter := fold_next(Iter)}};
                {stop, S} -> {stop, S}
            end;
        [] -> {stop, State}
    end.

maybe_length(L) when is_list(L) -> length(L);
maybe_length(I) when is_integer(I) -> I.

pretty_print_tuple_list([]) ->
    ok;
pretty_print_tuple_list(TList) ->
    MaxSize = lists:max([tuple_size(T) || T <- TList]),
    L = [pad([lists:flatten(io_lib:format("~p", [Item])) || Item <- tuple_to_list(T)], MaxSize) || T <- TList],
    Widths = lists:foldl(fun(T, CurWidths) ->
                                 [max(W, length(Item)+2) || {W, Item} <- lists:zip(CurWidths, T)]
                         end, lists:duplicate(MaxSize, 2), L),
    [begin
         X = [[Item, lists:duplicate(W-length(Item), $ )] || {W, Item} <- lists:zip(Widths, T)],
         io:format("~s~n", [X])
     end || T<- L],
    ok.

pad(L, Size) when length(L) < Size -> L ++ lists:duplicate(Size-length(L), "");
pad(L, _) -> L.

usec_from_now({MegaSecs, Secs, Usecs}) ->
    (MegaSecs * 1000000 + Secs) * 1000000 + Usecs.

-spec pred(pred(T), T) -> boolean().
pred(Pred, Arg) ->
    try Pred(Arg)
    catch _:_ -> false
    end.
