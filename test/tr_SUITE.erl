-module(tr_SUITE).
-compile([export_all, nowarn_export_all]).

-include_lib("stdlib/include/assert.hrl").
-include("tr.hrl").

-import(tr_helper, [wait_for_traces/1]).

expect_log(Level, Regexp) ->
    receive
        {Level, Log} ->
            case re:run(Log, Regexp) of
                nomatch ->
                    ct:pal("Skipping unexpected log message (~p): ~p", [Level, Log]),
                    expect_log(Level, Regexp);
                {match, _} ->
                    ok
            end
    after 5000 ->
            ct:fail("Expected log message not received")
    end.

%% CT callbacks

all() ->
    [{group, start_stop},
     {group, trace},
     {group, range},
     {group, traceback},
     {group, util},
     {group, call_stat},
     {group, call_tree_stat}].

suite() ->
    [{timetrap, {seconds, 30}}].

groups() ->
    [{start_stop, [limit,
                   stop_while_tracing,
                   stop_with_running_preds,
                   duplicates]},
     {trace, [restart_tracing,
              single_pid,
              single_pid_with_msg,
              msg_after_traced_call,
              new_children_first,
              new_children_all]},
     {range, [ranges,
              ranges_max_depth,
              range,
              range_max_depth,
              ranges_with_messages,
              incomplete_ranges]},
     {traceback, [single_tb,
                  indexed_tb,
                  indexed_tb_interleaved,
                  single_tb_with_messages,
                  tb,
                  tb_bottom_up,
                  tb_limit,
                  tb_longest,
                  tb_all,
                  tb_all_limit,
                  tb_trees,
                  tb_tree,
                  tb_tree_longest,
                  tb_roots,
                  tb_root]},
     {util, [contains,
             match,
             compile_pred,
             named_preds,
             named_selectors,
             records,
             do,
             lookup,
             next,
             prev,
             to_map,
             to_preview,
             preview,
             preview_levels,
             preview_args,
             preview_binary,
             preview_boundaries,
             preview_budget]},
     {call_stat, [simple_total,
                  tree_total,
                  simple_total_with_messages,
                  acc_and_own_for_recursion,
                  acc_and_own_for_recursion_with_exception,
                  acc_and_own_for_mixed_outcomes,
                  acc_and_own_for_unfinished_parent,
                  acc_and_own_for_indirect_recursion,
                  dump_and_load,
                  interleave,
                  call_without_return,
                  return_without_call,
                  sorted_call_stat_options]},
     {call_tree_stat, [top_call_trees,
                       top_call_trees_with_messages]}].

init_per_group(start_stop, Config) ->
    Config;
init_per_group(_Group, Config) ->
    ok = application:start(erlang_doctor),
    Config.

end_per_group(start_stop, _Config) ->
    ok;
end_per_group(_Group, _Config) ->
    ok = application:stop(erlang_doctor).

init_per_testcase(_TC, Config) ->
    logger:add_handler(?MODULE, ?MODULE, #{config => self()}),
    Config.

end_per_testcase(_TC, _Config) ->
    logger:remove_handler(?MODULE),
    case lists:keymember(erlang_doctor, 1, application:which_applications()) of
        false ->
            try tr:stop() catch _:_ -> ok end; % cleanup in case of failed tests
        true ->
            try tr:stop_tracing() catch _:_ -> ok end, % cleanup in case of failed tests
            tr:clean()
    end.

%% Test cases

limit(_Config) ->
    tr:start(#{limit => 2}),
    MFA = {?MODULE, factorial, 1},
    tr:trace([MFA]),
    factorial(1),
    expect_log(warning, "Reached trace limit 2"),
    expect_log(warning, "Tracer process <.+> exited with reason shutdown"),
    wait_for_traces(2),

    %% expect only first 2 calls
    [#tr{index = 1, event = call, mfa = MFA, data = [1]},
     #tr{index = 2, event = call, mfa = MFA, data = [0]}] = tr:select(),
    tr:stop().

stop_while_tracing(_Config) ->
    tr:start(),
    tr:trace([{?MODULE, fib, 1}]),
    fib(1),
    wait_for_traces(2),
    tr:stop(), %% Stop tr when tracing is still enabled
    tr:start(),
    MFA = {?MODULE, factorial, 1},
    tr:trace([MFA]),
    fib(0), % Shouldn't be traced anymore
    factorial(0),

    %% Expect only factorial
    [#tr{index = 1, event = call, mfa = MFA, data = [0]},
     #tr{index = 2, event = return, mfa = MFA, data = 1}] = tr:select(),
    tr:stop().

stop_with_running_preds(_Config) ->
    ok = application:start(erlang_doctor),
    try
        start_blocked_pred(on_stop),
        tr:compile_selector(on_stop, <<"fun(#tr{mfa = MFA}) -> MFA end">>),
        start_blocked_pred(on_delete),
        ok = tr:delete_pred(on_delete),
        ?assertNot(code:is_loaded(tr_compiled_pred_on_delete)),
        ?assertNot(erlang:check_old_code(tr_compiled_pred_on_delete))
    after
        ok = application:stop(erlang_doctor)
    end,
    ?assertNot(code:is_loaded(tr_compiled_selector_on_stop)),
    ?assertNot(erlang:check_old_code(tr_compiled_selector_on_stop)),
    ?assertNot(code:is_loaded(tr_compiled_pred_on_stop)),
    ?assertNot(erlang:check_old_code(tr_compiled_pred_on_stop)).

start_blocked_pred(Name) ->
    Pred = tr:compile_pred(Name, <<"fun(P) -> P ! self(), receive after 5000 -> true end end">>),
    Parent = self(),
    Pid = spawn(fun() -> Pred(Parent) end),
    receive Pid -> ok end.

duplicates(_Config) ->
    {ok, Pid} = tr:start(),
    {error, {already_started, Pid}} = tr:start(),

    ok = tr:trace([?MODULE]),
    {error, already_tracing} = tr:trace([?MODULE]),

    ok = tr:stop_tracing(),
    {error, not_tracing} = tr:stop_tracing(),

    ok = tr:stop(),
    ?assertExit(noproc, tr:stop()).

restart_tracing(_Config) ->
    #{tab := trace, generation := Gen, next_index := 1} = tr:table_info(),
    MFA = {?MODULE, fib, 1},
    ok = tr:trace([MFA], [self()]),
    fib(0),
    wait_for_traces(2),
    ok = tr:stop_tracing(),
    ok = tr:trace([MFA], [self()]),
    fib(1),
    wait_for_traces(4),
    ok = tr:stop_tracing(),
    [#tr{index = 1, data = [0]}, #tr{index = 2, data = 0},
     #tr{index = 3, data = [1]}, #tr{index = 4, data = 1}] = tr:select(),
    #{generation := Gen, next_index := 5} = tr:table_info(),
    ok = tr:clean(),
    #{generation := NewGen, next_index := 1} = tr:table_info(),
    ?assertNotEqual(Gen, NewGen).

single_pid(_Config) ->
    Pid = spawn_link(fun ?MODULE:async_factorial/0),
    MFA = {?MODULE, factorial, 1},
    tr:trace([MFA], [Pid]),
    factorial(0),
    Pid ! {do_factorial, 0, self()},
    receive {ok, _} -> ok end,
    wait_for_traces(2),
    tr:stop_tracing(),
    Pid ! stop,

    %% expect only traces from Pid
    [#tr{index = 1, event = call, mfa = MFA, pid = Pid, data = [0]},
     #tr{index = 2, event = return, mfa = MFA, pid = Pid, data = 1}] = tr:select().

single_pid_with_msg(_Config) ->
    Pid = spawn_link(fun ?MODULE:async_factorial/0),
    MFA = {?MODULE, factorial, 1},
    tr:trace(#{modules => [MFA], pids => [Pid], msg => all, msg_trigger => always}),
    factorial(0),
    Self = self(),
    Pid ! {do_factorial, 0, Self},
    receive {ok, _} -> ok end,
    wait_for_traces(4),
    tr:stop_tracing(),
    Pid ! stop,

    %% expect only traces from Pid
    [#tr{index = 1, event = recv, pid = Pid, data = {do_factorial, 0, Self}},
     #tr{index = 2, event = call, mfa = MFA, pid = Pid, data = [0]},
     #tr{index = 3, event = return, mfa = MFA, pid = Pid, data = 1},
     #tr{index = 4, event = send, pid = Pid, data = {ok, 1}, info = {Self, true}}] = tr:select().

msg_after_traced_call(_Config) ->
    Pid = spawn_link(fun ?MODULE:async_factorial/0),
    MFA = {?MODULE, factorial, 1},
    tr:trace(#{modules => [MFA], pids => [Pid], msg => all}),
    Self = self(),
    Pid ! {do_factorial, 0, Self},
    receive {ok, _} -> ok end,
    Pid ! stop,
    wait_for_traces(4),
    tr:stop_tracing(),

    %% message traces for Pid are stored after the call to factorial/1
    [#tr{index = 1, event = call, mfa = MFA, pid = Pid, data = [0]},
     #tr{index = 2, event = return, mfa = MFA, pid = Pid, data = 1},
     #tr{index = 3, event = send, pid = Pid, data = {ok, 1}, info = {Self, true}},
     #tr{index = 4, event = recv, pid = Pid, data = stop}] = tr:select().

new_children_first(_Config) ->
    %% Start a parent process before tracing
    Parent = self(),
    ParentPid = spawn_link(fun() -> spawner_loop(Parent) end),
    receive {spawner_ready, ParentPid} -> ok end,

    %% Trace only the parent with new_children => first
    MFA = {?MODULE, traced_child_fun, 1},
    tr:trace(#{modules => [MFA], pids => [ParentPid], new_children => first}),

    %% Spawn two children from the parent - only the first should be traced
    ParentPid ! {spawn_child, 1},
    Child1 = receive {child_spawned, Ch1, 1} -> Ch1 end,
    ParentPid ! {spawn_child, 2},
    Child2 = receive {child_spawned, Ch2, 2} -> Ch2 end,

    %% Wait for traces - only 2 traces from the first child (call + return)
    wait_for_traces(2),
    tr:stop_tracing(),

    %% Clean up
    ParentPid ! stop,

    %% Verify only the first child's traces are collected
    [#tr{index = 1, event = call, mfa = MFA, pid = Child1, data = [1]},
     #tr{index = 2, event = return, mfa = MFA, pid = Child1, data = 1}] = tr:select(),

    %% Verify Child2 is different from Child1
    ?assertNotEqual(Child1, Child2).

new_children_all(_Config) ->
    %% Start a parent process before tracing
    Parent = self(),
    ParentPid = spawn_link(fun() -> spawner_loop(Parent) end),
    receive {spawner_ready, ParentPid} -> ok end,

    %% Trace only the parent with new_children => all
    MFA = {?MODULE, traced_child_fun, 1},
    tr:trace(#{modules => [MFA], pids => [ParentPid], new_children => all}),

    %% Spawn two children from the parent - both should be traced
    ParentPid ! {spawn_child, 1},
    Child1 = receive {child_spawned, Ch1, 1} -> Ch1 end,
    ParentPid ! {spawn_child, 2},
    Child2 = receive {child_spawned, Ch2, 2} -> Ch2 end,

    %% Wait for traces - 4 traces total (2 from each child)
    wait_for_traces(4),
    tr:stop_tracing(),

    %% Clean up
    ParentPid ! stop,

    %% Verify both children's traces are collected
    [#tr{index = 1, event = call, mfa = MFA, pid = Child1, data = [1]},
     #tr{index = 2, event = return, mfa = MFA, pid = Child1, data = 1},
     #tr{index = 3, event = call, mfa = MFA, pid = Child2, data = [2]},
     #tr{index = 4, event = return, mfa = MFA, pid = Child2, data = 2}] = tr:select(),

    %% Verify Child2 is different from Child1
    ?assertNotEqual(Child1, Child2).

ranges(_Config) ->
    Traces = trace_fib3(),

    %% all traces from fib(3)
    [Traces] = tr:ranges(fun(#tr{event = call}) -> true end),

    %% nothing because 'return' is not a call
    [] = tr:ranges(fun(#tr{event = return}) -> true end),

    %% all traces from both calls to fib(2)
    Range1a = lists:sublist(Traces, 3, 2),
    Range1b = lists:sublist(Traces, 8, 2),
    [Range1a, Range1b] = tr:ranges(fun(#tr{data = [1]}) -> true end).

ranges_max_depth(_Config) ->
    Traces = trace_fib3(),

    %% fib(3) and its return
    Range1 = [hd(Traces), lists:last(Traces)],
    [Range1] = tr:ranges(fun(#tr{event = call}) -> true end, #{max_depth => 1}),

    %% fib(3) with fib(2) and fib(1) inside
    Range2 = lists:sublist(Traces, 2) ++ lists:sublist(Traces, 7, 4),
    [Range2] = tr:ranges(fun(#tr{event = call}) -> true end, #{max_depth => 2}).

range(_Config) ->
    Traces = trace_fib3(),

    %% all traces from fib(3)
    Traces = tr:range(fun(#tr{event = call}) -> true end),
    Traces = tr:range(1),
    Traces = tr:range(hd(Traces)),
    ?assertEqual([tr:to_preview(hd(Traces), 32, 100)],
                 tr:range(hd(Traces), #{max_traces => 1, trace_format => {preview, 32, 100}})),

    %% return is not a call
    ?assertException(error, badarg, tr:range(fun(#tr{event = return}) -> true end)),
    ?assertError({badmatch, #tr{event = return}}, tr:range(4)),

    %% all traces from the first call to fib(1)
    Range1 = lists:sublist(Traces, 3, 2),
    Range1 = tr:range(3),
    ?assertError(function_clause, tr:range(3, #{max_traces => 2, output => incomplete})),
    Range1 = tr:range(hd(Range1), #{tab => Traces}),
    Range1 = tr:range(fun(#tr{data = [1]}) -> true end),

    Partial = lists:sublist(Traces, 4),
    Tab = ets:new(partial, [named_table, ordered_set, {keypos, #tr.index}]),
    ets:insert(Tab, Partial),
    Partial = tr:range(1, #{tab => Tab}),
    [Partial] = tr:ranges(fun(_) -> true end, #{tab => Tab, output => incomplete}).

range_max_depth(_Config) ->
    Traces = trace_fib3(),

    %% fib(3) and its return
    Range1 = [hd(Traces), lists:last(Traces)],
    Range1 = tr:range(fun(#tr{event = call}) -> true end, #{max_depth => 1}),

    %% fib(3) with fib(2) and fib(1) inside
    Range2 = lists:sublist(Traces, 2) ++ lists:sublist(Traces, 7, 4),
    Range2 = tr:range(1, #{max_depth => 2}),
    Limits = #{max_depth => 2, max_traces => 3},
    ?assertEqual(lists:sublist(Range2, 3), tr:range(1, Limits#{output => incomplete})),
    ?assertError(function_clause, tr:range(1, Limits#{output => complete})),
    Range2 = tr:range(fun(#tr{event = call}) -> true end, #{max_depth => 2}).

ranges_with_messages(_Config) ->
    Traces = trace_wait_and_reply(),

    %% all traces from the root call with messages
    Traces = tr:range(1, #{max_depth => 2}),
    [Traces] = tr:ranges(fun(#tr{}) -> true end),

    %% nothing because 'send' is not a call
    [] = tr:ranges(fun(#tr{event = send}) -> true end),

    %% root call and its return without messages (they have depth of 2)
    Range1 = [hd(Traces), lists:last(Traces)],
    Range1 = tr:range(1, #{max_depth => 1}),
    [Range1] = tr:ranges(fun(#tr{}) -> true end, #{max_depth => 1}).

incomplete_ranges(_Config) ->
    Self = self(),
    MFA = {?MODULE, wait_and_reply, 1},
    tr:trace(#{modules => [MFA]}),
    Pid1 = spawn_link(?MODULE, wait_and_reply, [self()]),
    Pid2 = spawn_link(?MODULE, wait_and_reply, [self()]),
    receive {started, Pid1} -> ok end,
    receive {started, Pid2} -> ok end,
    Pid2 ! reply,
    receive {finished, Pid2} -> ok end,

    %% Pid1 finished, but Pid1 didn't
    wait_for_traces(3),
    tr:stop_tracing(),
    Pid1 ! reply,
    receive {finished, Pid1} -> ok end,

    [#tr{index = 1, pid = Pid1, event = call, mfa = MFA, data = [Self]},
     #tr{index = 2, pid = Pid2, event = call, mfa = MFA, data = [Self]},
     #tr{index = 3, pid = Pid2, event = return, mfa = MFA, data = {finished, Pid2}}] =
        [T1, T2, T3] = tr:select(),

    %% Ranges with missing returns are included at the end
    [T1] = tr:range(1),
    [[T2, T3], [T1]] = tr:ranges(fun(#tr{}) -> true end),
    [[T2, T3], [T1]] = tr:ranges(fun(#tr{}) -> true end, #{output => all}),

    %% Skip ranges with missing returns
    [T2, T3] = tr:range(T2, #{output => complete}),
    ?assertError(function_clause, tr:range(1, #{output => complete})),
    [[T2, T3]] = tr:ranges(fun(#tr{}) -> true end, #{output => complete}),

    %% Only ranges with missing returns
    [T1] = tr:range(1, #{output => incomplete}),
    ?assertError(function_clause, tr:range(T2, #{output => incomplete})),
    [[T1]] = tr:ranges(fun(#tr{}) -> true end, #{output => incomplete}).

contains(_Config) ->
    trace_fib3(),
    Result = tr:filter(fun(T) -> tr:contains_data(1, T) end),
    ?assertMatch([#tr{index = 3, event = call, data = [1]},
                  #tr{index = 4, event = return, data = 1},
                  #tr{index = 7, event = return, data = 1},
                  #tr{index = 8, event = call, data = [1]},
                  #tr{index = 9, event = return, data = 1}], Result),
    ?assertEqual(Result, tr:filter(fun(#tr{data = Data}) -> tr:contains_val(1, Data) end)).

match(_Config) ->
    trace_fib3(),
    Pred = fun([N]) -> N > 1 end,
    Result = tr:filter(fun(T) -> tr:match_data(Pred, T) end),
    ?assertMatch([#tr{index = 1, event = call, data = [3]},
                  #tr{index = 2, event = call, data = [2]}], Result),
    ?assertEqual(Result, tr:filter(fun(#tr{data = Data}) -> tr:match_val(Pred, Data) end)).

compile_pred(_Config) ->
    Calls = <<"fun(#tr{event = E}) -> E =:= call end">>,
    Returns = <<"fun(#tr{event = E}) -> E =:= return end">>,
    Invalid = <<"fun(_) -> Unbound end">>,

    IsCall = tr:compile_pred(events, Calls),
    ?assertEqual(IsCall, tr:pred_fun(events)),
    ?assertEqual({error, already_exists}, tr:compile_pred(events, Returns)),
    ?assertEqual({error, already_exists}, tr:compile_pred(events, Invalid)),
    ?assertError(_, tr:compile_pred(invalid, Invalid)),
    ok = tr:clean(),
    ?assertEqual(#{events => Calls}, tr:preds()),
    ?assertNot(IsCall(#tr{event = return})),

    ok = tr:delete_pred(events),
    ?assertError(not_found, tr:pred_fun(events)),
    IsReturn = tr:compile_pred(events, Returns),
    ?assert(IsReturn(#tr{event = return})),
    ok = tr:delete_pred(events).

records(Config) ->
    ?assertEqual(#{tr => record_info(fields, tr), node => record_info(fields, node)},
                 tr:records(?MODULE)),
    ?assertEqual(#{}, tr:records(tr_helper)),
    ?assertEqual({error, module_not_found}, tr:records(tr_missing_module)),
    Dir = proplists:get_value(priv_dir, Config),
    Module = tr_no_debug_info,
    {ok, Module, Beam} = compile:forms([{attribute, 1, module, Module}], [no_debug_info]),
    ok = file:write_file(filename:join(Dir, "tr_no_debug_info.beam"), Beam),
    true = code:add_patha(Dir),
    try
        ?assertEqual({error, no_abstract_code}, tr:records(Module))
    after
        code:del_path(Dir)
    end.

named_selectors(_Config) ->
    Source = <<"fun(#tr{mfa = {mod, foo, 4}, data = [_, Arg, {Key, _}, _]}) -> {Arg, Key} end">>,
    Pred = tr:compile_pred(grouping, <<"fun(_) -> true end">>),
    KeyF = tr:compile_selector(grouping, Source),
    ?assertEqual(KeyF, tr:selector_fun(grouping)),
    ?assertEqual(KeyF, tr:selector_fun(KeyF)),
    ?assertEqual({error, already_exists}, tr:compile_selector(grouping, <<"invalid">>)),
    ?assertError(_, tr:compile_selector(invalid, <<"fun(_) -> Unbound end">>)),
    ok = tr:clean(),
    ?assertEqual(#{grouping => Source}, tr:selectors()),

    Call = #tr{event = call, pid = self(), mfa = {mod, foo, 4}, data = [a, b, {c, d}, e]},
    Return = Call#tr{event = return, data = ok},
    Other = Call#tr{mfa = {mod, bar, 4}},
    Traces = [Call#tr{ts = 1}, Return#tr{ts = 4},
              Other#tr{ts = 5}, Other#tr{event = return, ts = 8},
              Call#tr{ts = 9, data = [x, b, {c, y}, z]}, Return#tr{ts = 13}],
    Options = #{tab => Traces},
    ?assertEqual(#{{b, c} => {2, 7, 7}}, tr:call_stat(grouping, Options)),
    ?assertEqual([{{b, c}, 2, 7, 7}], tr:sorted_call_stat(grouping, Options#{filter => complete})),
    ?assertEqual(tr:call_stat(KeyF), tr:call_stat(grouping)),

    ok = tr:delete_selector(grouping),
    ?assertNot(code:is_loaded(tr_compiled_selector_grouping)),
    ?assertEqual({error, not_found}, tr:delete_selector(grouping)),
    ?assertError(not_found, tr:call_stat(grouping)),
    ?assertEqual(Pred, tr:pred_fun(grouping)),
    ok = tr:delete_pred(grouping).

named_preds(_Config) ->
    [T1, T2 | _] = trace_fib3(),
    Pred = tr:compile_pred(calls, <<"fun(#tr{event = call, data = [N]}) -> N > 1 end">>),
    #{next_index := Next} = tr:table_info(),
    ByName = #{pred => calls},

    ?assertEqual([T1, T2], tr:filter(calls)),
    ?assertEqual([T2, T1], tr:filter_prev(Next, ByName)),
    ?assertEqual([T2], tr:filter_next(T1, ByName)),
    ?assertEqual(T2, tr:prev(Next, ByName)),
    ?assertEqual(T2, tr:next(T1, ByName)),

    ?assertEqual(tr:range(Pred), tr:range(calls)),
    ?assertEqual(tr:ranges(Pred), tr:ranges(calls)),
    ?assertEqual(tr:traceback(Pred), tr:traceback(calls)),
    ?assertEqual(tr:tracebacks(Pred), tr:tracebacks(calls)),
    ok = tr:delete_pred(calls),

    tr:compile_pred(two, <<"fun(N) -> N =:= 2 end">>),
    ?assert(tr:match_data(two, T2)),
    ?assert(tr:match_val(two, #{nested => [{1, 2}]})),
    ok = tr:delete_pred(two).

do(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(2),
    wait_for_traces(6),
    tr:stop_tracing(),
    MFA = {?MODULE, fib, 1},
    [T1 = #tr{index = 1, event = call, mfa = MFA, data = [2]},
     #tr{index = 2, event = call, mfa = MFA, data = [1]},
     #tr{index = 3, event = return, mfa = MFA, data = 1},
     T4 = #tr{index = 4, event = call, mfa = MFA, data = [0]},
     #tr{index = 5, event = return, mfa = MFA, data = 0},
     #tr{index = 6, event = return, mfa = MFA, data = 1}] = tr:select(),
    1 = tr:do(T1),
    0 = tr:do(T4),
    1 = tr:do(1),
    0 = tr:do(4).

lookup(_Config) ->
    trace_interleaved(),
    T = tr:lookup(1),
    ?assertEqual(list_to_binary(pid_to_list(self())), tr:preview(1, [1], 64, 2)),
    ?assertEqual(tr:to_map(T), tr:lookup(1, #{trace_format => map})),
    ?assertEqual(tr:to_preview(T, 64, 1), tr:lookup(1, #{trace_format => {preview, 64, 1}})),
    [?assertError({case_clause, Format}, tr:lookup(1, #{trace_format => Format}))
     || Format <- [preview, {preview, 64}, {preview, infinity, 1}, {preview, 2, 1},
                   {preview, 64, 0}, {preview, 64, infinity}]].

next(_Config) ->
    {P1, P2} = trace_interleaved(),
    [T1 = #tr{index = 1, pid = P1, event = call},
     T2 = #tr{index = 2, pid = P2, event = call},
     T3 = #tr{index = 3, pid = P1, event = return},
     T4 = #tr{index = 4, pid = P2, event = return}] = tr:select(),
    ?assertEqual(T2, tr:next(T1)),
    ?assertEqual(T2, tr:next(1)),
    ?assertEqual(T3, tr:seq_next(T1)),
    ?assertEqual(T3, tr:seq_next(1)),
    Pred = fun(#tr{pid = P, event = return}) -> P =/= P1 end,
    ?assertEqual(T4, tr:next(T1, #{pred => Pred})),
    ?assertEqual(T4, tr:next(1, #{pred => Pred})),
    ?assertEqual(tr:to_map(T4), tr:next(T1, #{pred => Pred, trace_format => map})),
    ?assertEqual([T2, T3], tr:filter_next(T1, #{max_returned => 2})),
    ?assertEqual([T4], tr:filter_next(1, #{pred => Pred, max_returned => 1})),
    ?assertEqual([], tr:filter_next(1, #{pred => Pred, max_scanned => 2})),
    ?assertError(not_found, tr:next(T4)).

prev(_Config) ->
    {P1, P2} = trace_interleaved(),
    [T1 = #tr{index = 1, pid = P1, event = call},
     T2 = #tr{index = 2, pid = P2, event = call},
     T3 = #tr{index = 3, pid = P1, event = return},
     T4 = #tr{index = 4, pid = P2, event = return}] = tr:select(),
    ?assertEqual(T3, tr:prev(T4)),
    ?assertEqual(T3, tr:prev(4)),
    ?assertEqual(T2, tr:seq_prev(T4)),
    ?assertEqual(T2, tr:seq_prev(4)),
    Pred = fun(#tr{pid = P, event = call}) -> P =/= P2 end,
    ?assertEqual(T1, tr:prev(T4, #{pred => Pred})),
    ?assertEqual(T1, tr:prev(4, #{pred => Pred})),
    ?assertMatch(#{index := 1, data := [<<"...">>]},
                 tr:prev(4, #{pred => Pred, trace_format => {preview, 3, 100}})),
    ?assertEqual([T3, T2, T1], tr:filter_prev(4, #{})),
    ?assertEqual([tr:to_preview(T1, 64, 100)], tr:filter_prev(T4, #{pred => Pred, trace_format => {preview, 64, 100}})),
    ?assertEqual([], tr:filter_prev(T4, #{pred => Pred, max_scanned => 2, max_returned => 1})),
    ?assertEqual([], tr:filter_prev(T1, #{max_returned => 1})),
    ?assertError(not_found, tr:prev(T1)).

to_map(_Config) ->
    Pid = erlang:list_to_pid("<0.115.0>"),
    Trace = #tr{index = 5,
                pid = Pid,
                event = call,
                mfa = {lists,keyfind,3},
                data = [syntax_colors,1,[]],
                ts = 1766078114348924,
                info = no_info},
    ?assertEqual(#{record => tr,
                   index => 5,
                   pid => Pid,
                   event => call,
                   mfa => {lists,keyfind,3},
                   data => [syntax_colors,1,[]],
                   ts => 1766078114348924,
                   info => no_info},
                 tr:to_map(Trace)).

to_preview(_Config) ->
    Trace = #tr{index = 1, pid = self(), event = recv, data = "café noir", ts = 1},
    Timestamp = list_to_binary(tr:ts(Trace)),
    Full = tr:to_preview(Trace, 20, 100),
    Pid = list_to_binary(pid_to_list(self())),
    ?assertEqual(#{index => 1, pid => Pid, event => recv, mfa => no_mfa,
                   data => <<"\"café noir\""/utf8>>, ts => Timestamp, info => no_info}, Full),
    Send = Trace#tr{event = send, info = {list_to_pid("<0.115.0>"), false}},
    ?assertMatch(#{pid := Pid, info := {<<"<0.115.0>">>, false}}, tr:to_preview(Send, 20, 100)),
    Nested = [{ok, #{key => "ABC"}}, [1, 2]],
    ?assertEqual([{<<"ok">>, #{map => [{<<"key">>, <<"\"ABC\"">>}]}}, [<<"1">>, <<"2">>]],
                 maps:get(data, tr:to_preview(Trace#tr{data = Nested}, 256, 100))),
    %% Preserve both entries even when the key previews coincide.
    Collision = Trace#tr{data = #{long_key_one => a, long_key_two => b}},
    ?assertEqual(#{map => [{<<"...">>, <<"a">>}, {<<"...">>, <<"b">>}]},
                 maps:get(data, tr:to_preview(Collision, 39, 100))),
    ?assertError(function_clause, tr:to_preview(Trace, 2, 100)),
    ?assertMatch(#{data := <<"...">>}, tr:to_preview(Trace, 3, 100)),
    Exception = Trace#tr{event = exception, data = {error, badarg}},
    ?assertMatch(#{data := {error, <<"badarg">>}}, tr:to_preview(Exception, 6, 100)),
    %% The byte limit cuts through é, so the preview ends before it.
    ?assertMatch(#{data := <<"\"caf...">>}, tr:to_preview(Trace, 8, 100)).

preview(_Config) ->
    T = #tr{event = call, data = [{ok, #{10 => ten, 2 => [foo, bar]}}]},
    ?assertEqual(<<"10">>, tr:preview(T, [1, 2, 2, 1], 64, 1)),
    ?assertEqual(<<"bar">>, tr:preview(T, [1, 2, 1, 2, 2], 3, 1)),
    ?assertEqual([<<"foo">>, <<"bar">>], tr:preview(T, [1, 2, 1, 2], 64, 2)),
    ?assertEqual({<<"10">>, <<"ten">>}, tr:preview(T, [1, 2, 2], 64, 2)),
    ?assertException(error, _, tr:preview(T, [], 64, 2)),
    ?assertException(error, _, tr:preview(T, [2], 64, 2)).

preview_levels(_Config) ->
    Trace = #tr{index = 1, pid = self(), event = return, data = {ok, [a, b]}, ts = 1},
    Preview = fun(T, Level) -> maps:get(data, tr:to_preview(T, 256, Level)) end,
    ?assertError(function_clause, Preview(Trace, 0)),
    ?assertError(function_clause, Preview(Trace, 1.5)),
    ?assertEqual(<<"{ok,[a,b]}">>, Preview(Trace, 1)),
    ?assertEqual({<<"ok">>, <<"[a,b]">>}, Preview(Trace, 2)),
    ?assertEqual({<<"ok">>, [<<"a">>, <<"b">>]}, Preview(Trace, 3)),
    %% Map keys and values have different indentation but the same nesting level.
    Map = Trace#tr{data = #{{key} => {value}}},
    ?assertEqual(#{map => [{<<"{key}">>, <<"{value}">>}]}, Preview(Map, 2)),
    ?assertEqual(#{map => [{{<<"key">>}, {<<"value">>}}]}, Preview(Map, 3)),
    Call = Trace#tr{event = call, data = [{a, b}]},
    ?assertEqual(<<"[{a,b}]">>, Preview(Call, 1)),
    ?assertEqual(<<"[65,66,67]">>, Preview(Call#tr{data = [65, 66, 67]}, 1)),
    ?assertEqual(<<"[\"ABC\"]">>, Preview(Call#tr{data = ["ABC"]}, 1)),
    ?assertEqual([<<"{a,b}">>], Preview(Call, 2)),
    ?assertEqual([{<<"a">>, <<"b">>}], Preview(Call, 3)),
    Exception = Trace#tr{event = exception, data = {error, {badmatch, x}}},
    ?assertEqual({error, <<"{badmatch,x}">>}, Preview(Exception, 1)),
    ?assertEqual({error, {<<"badmatch">>, <<"x">>}}, Preview(Exception, 2)).

preview_args(_Config) ->
    Call = #tr{index = 1, pid = self(), event = call, ts = 1},
    Preview = fun(Args, Max) -> maps:get(data, tr:to_preview(Call#tr{data = Args}, Max, 100)) end,
    ?assertEqual([], Preview([], 3)),
    %% Arguments start at level zero and share the full budget.
    ?assertEqual([[<<"abc">>], [<<"def">>]], Preview([[abc], [def]], 18)),
    ?assertEqual([<<"65">>], Preview([65], 3)),
    ?assertEqual([<<"65">>, <<"66">>, <<"67">>], Preview([65, 66, 67], 9)),
    ?assertMatch(<<"[", _/binary>>, Preview([65, 66, 67], 8)),
    ?assertEqual([<<"\"ABC\"">>, {<<"ok">>, <<"42">>}], Preview(["ABC", {ok, 42}], 100)),
    ?assertEqual([<<"1">>, <<"...">>], Preview([1, <<0:800>>], 6)),
    [Small, Large] = Preview([abcdefgh, abcdefghijklmnopqrstuvwxyz], 16),
    ?assert(byte_size(Small) < byte_size(Large)),
    ?assertEqual(16, byte_size(Small) + byte_size(Large)),
    ?assertEqual([<<"abc...">>, <<"abc...">>], Preview([abcdefgh, abcdefgh], 12)).

preview_binary(_Config) ->
    Trace = #tr{index = 1, pid = self(), event = recv, ts = 1},
    Preview = fun(Data, Max) -> maps:get(data, tr:to_preview(Trace#tr{data = Data}, Max, 100)) end,
    Prefix = binary:copy(<<"x">>, 110),
    Mixed = <<Prefix/binary, 0>>,
    ?assertEqual(<<"<<\"", Prefix/binary, "\">>">>, Preview(Prefix, 1024)),
    ?assertMatch(<<"<<\"xxx", _/binary>>, Preview(Prefix, 64)),
    ?assertEqual(iolist_to_binary(io_lib:format("~lp", [Mixed])), Preview(Mixed, 1024)),
    ?assert(byte_size(Preview(Mixed, 200)) =< 200).

preview_boundaries(_Config) ->
    Trace = #tr{index = 1, pid = self(), event = return, ts = 1},
    Preview = fun(Data, Max) -> maps:get(data, tr:to_preview(Trace#tr{data = Data}, Max, 100)) end,
    lists:foreach(
      fun({Data, Expected, Limit}) ->
          ?assertEqual(Expected, Preview(Data, Limit)),
          ?assert(is_binary(Preview(Data, Limit - 1)))
      end,
      [{[abc], [<<"abc">>], 9},
       {{abc}, {<<"abc">>}, 9},
       {[abc, def], [<<"abc">>, <<"def">>], 16},
       {{abc, def}, {<<"abc">>, <<"def">>}, 16},
       {#{abc => def}, #{map => [{<<"abc">>, <<"def">>}]}, 21},
       {#{abc => def, ghi => jkl}, #{map => [{<<"abc">>, <<"def">>}, {<<"ghi">>, <<"jkl">>}]}, 39}]),
    ?assertEqual({[<<"abc">>]}, Preview({[abc]}, 19)),
    ?assert(is_binary(element(1, Preview({[abc]}, 18)))),
    %% Equal-sized terms get equal budgets. The key needs 13 bytes at level 1,
    %% while the value needs 17 at level 2.
    Map = #{{abc} => {def}},
    #{map := [{Key, Value}]} = Preview(Map, 41),
    ?assertEqual({<<"abc">>}, Key),
    ?assert(is_binary(Value)),
    ?assertEqual(#{map => [{{<<"abc">>}, {<<"def">>}}]}, Preview(Map, 49)).

preview_budget(_Config) ->
    Trace = #tr{index = 1, pid = self(), event = recv, ts = 1},
    Deep = lists:foldl(fun(_, Acc) -> [{Acc}] end, abc, lists:seq(1, 200)),
    Terms = [Deep, [a | b], "abc", [{}, #{}, []],
             #{[abc, def] => {foo, [bar, baz]}, xyz => binary:copy(<<"x">>, 512)}],
    [begin
         #{data := Preview} = tr:to_preview(Trace#tr{data = Term}, Budget, 100),
         Size = iolist_size(multiline_preview(Preview, "")),
         ?assert(Size =< Budget)
     end || Term <- Terms, Budget <- lists:seq(3, 128) ++ [256, 1024, 65536]],
    ok.

multiline_preview(Text, _) when is_binary(Text) -> Text;
multiline_preview({}, _) -> "{}";
multiline_preview(#{map := []}, _) -> "#{}";
multiline_preview(Term, Indent) ->
    Next = ["  ", Indent],
    {Open, Items, Close} = case Term of
        L when is_list(L) -> {"[", [multiline_preview(E, Next) || E <- L], "]"};
        T when is_tuple(T) -> {"{", [multiline_preview(E, Next) || E <- tuple_to_list(T)], "}"};
        #{map := Entries} ->
            ValueIndent = ["  ", Next],
            Pairs = [[multiline_preview(K, Next), " =>\n", ValueIndent, multiline_preview(V, ValueIndent)]
                     || {K, V} <- Entries],
            {"#{", Pairs, "}"}
    end,
    [Open, "\n", Next, lists:join([",\n", Next], Items), "\n", Indent, Close].

single_tb(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),

    PredF = fun(#tr{event = return, data = N}) when N < 2 -> true end,
    TB = tr:traceback(PredF),
    ct:pal("Top-down TB: ~p~n", [TB]),
    ?assertMatch([#tr{data = [1]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}], TB),

    TB2 = tr:traceback(PredF, #{order => bottom_up}),
    ct:pal("Bottom-up TB: ~p~n", [TB2]),
    ?assertEqual(lists:reverse(TB), TB2).

indexed_tb(_Config) ->
    Traces = [Fib3, Fib2, _, _, Fib0 | _] = trace_fib3(),
    ?assertEqual([Fib0, Fib2, Fib3], tr:traceback(6)),
    ?assertEqual([Fib0, Fib2, Fib3], tr:traceback(6, #{tab => Traces})),
    ?assertEqual([Fib0, Fib2, Fib3], tr:traceback(Fib0, #{tab => Traces})),
    ?assertEqual([Fib2, Fib0], tr:traceback(Fib0, #{max_depth => 2, order => bottom_up})),
    ?assertEqual(Fib2, tr:traceback(6, #{format => root, max_depth => 2})),
    ?assertEqual([tr:to_preview(Fib0, 32, 100)],
                 tr:traceback(6, #{max_depth => 1, trace_format => {preview, 32, 100}})).

indexed_tb_interleaved(_Config) ->
    trace_interleaved(),
    [Call1, Call2, Return1, Return2] = tr:select(),
    ?assertEqual([Call1], tr:traceback(Return1)),
    ?assertEqual([Call2], tr:traceback(Return2)).

single_tb_with_messages(_Config) ->
    Traces = [Call, Send, Recv|_] = trace_wait_and_reply(),
    Return = lists:last(Traces),
    ?assertEqual([Call], tr:traceback(Send)),
    ?assertEqual([Call], tr:traceback(Recv)),
    ?assertEqual([Call], tr:traceback(Return)).

tb(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    ?assertEqual([], tr:tracebacks(fun(_) -> true end, #{tab => []})),
    ?assertMatch([[#tr{data = [4]}]], tr:tracebacks(fun(#tr{event = call}) -> true end)),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([[#tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [1]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [2]}, #tr{data = [4]}]], TBs).

tb_bottom_up(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{order => bottom_up}),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([[#tr{data = [4]}, #tr{data = [3]}, #tr{data = [2]}],
                  [#tr{data = [4]}, #tr{data = [3]}, #tr{data = [1]}],
                  [#tr{data = [4]}, #tr{data = [2]}]], TBs).

tb_limit(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{limit => 3}),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([[#tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}]], TBs).

tb_all(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{output => all}),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([[#tr{data = [1]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [0]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [1]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [1]}, #tr{data = [2]}, #tr{data = [4]}],
                  [#tr{data = [0]}, #tr{data = [2]}, #tr{data = [4]}],
                  [#tr{data = [2]}, #tr{data = [4]}]], TBs).

tb_longest(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{output => longest}),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([[#tr{data = [1]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [0]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [1]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [1]}, #tr{data = [2]}, #tr{data = [4]}],
                  [#tr{data = [0]}, #tr{data = [2]}, #tr{data = [4]}]], TBs).

tb_all_limit(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{limit => 3, output => all}),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([[#tr{data = [1]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [0]}, #tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}],
                  [#tr{data = [2]}, #tr{data = [3]}, #tr{data = [4]}]], TBs).

tb_trees(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                        #{format => tree}),
    ct:pal("~p~n", [TBs]),
    ?assertMatch([{#tr{data = [4]}, [{#tr{data = [3]}, [#tr{data = [2]},
                                                        #tr{data = [1]}]},
                                      #tr{data = [2]}]}], TBs).

tb_tree(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TB = tr:traceback(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                          #{format => tree}),
    ct:pal("~p~n", [TB]),
    ?assertMatch({#tr{data = [4]}, [{#tr{data = [3]}, [{#tr{data = [2]},
                                                        [#tr{data = [1]}]}]}]}, TB).

tb_tree_longest(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{format => tree, output => longest}),
    TBs = tr:tracebacks(fun(#tr{event = return, data = N}) when N < 2 -> true end,
                               #{format => tree, output => all}), %% same result for trees
    ct:pal("~p~n", [TBs]),
    ?assertMatch([{#tr{data = [4]}, [{#tr{data = [3]}, [{#tr{data = [2]}, [#tr{data = [1]},
                                                                           #tr{data = [0]}]},
                                                        #tr{data = [1]}]},
                                     {#tr{data = [2]}, [#tr{data = [1]},
                                                        #tr{data = [0]}]}]}], TBs).

tb_roots(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),

    Pred = fun(#tr{event = return, data = N}) when N < 2 -> true end,

    %% Option 1: call root/1 or roots/1 on a tree
    TBs = tr:tracebacks(Pred, #{format => tree}),
    Roots = tr:roots(TBs),
    ct:pal("Roots: ~p~n", [Roots]),
    ?assertMatch([#tr{data = [4]}], Roots),
    ?assertEqual(hd(Roots), tr:root(hd(TBs))),

    %% Option 2: directly use the root format
    ?assertEqual(Roots, tr:tracebacks(Pred, #{format => root})).
tb_root(_Config) ->
    tr:trace([{?MODULE, fib, 1}]),
    ?MODULE:fib(4),
    wait_for_traces(18),
    tr:stop_tracing(),

    Pred = fun(#tr{event = return, data = N}) when N < 2 -> true end,

    Root = tr:traceback(Pred, #{format => root}),
    ?assertMatch(#tr{data = [4]}, Root).

simple_total(_Config) ->
    tr:trace([{?MODULE, factorial, 1}]),
    ?MODULE:factorial(2),
    wait_for_traces(6),
    [{total, 3, Acc1, Acc1}] = tr:sorted_call_stat(fun(_) -> total end),
    ?MODULE:factorial(1),
    wait_for_traces(10),
    [{total, 5, Acc2, Acc2}] = tr:sorted_call_stat(fun(_) -> total end),
    ?assertEqual(true, Acc1 < Acc2),
    tr:stop_tracing(),
    timer:sleep(10),

    %% Tracing disabled
    ?MODULE:factorial(1),
    timer:sleep(10),
    [{total, 5, Acc2, Acc2}] = tr:sorted_call_stat(fun(_) -> total end),

    %% Tracing enabled for a different function
    tr:trace([{?MODULE, factorial2, 1}]),
    ?MODULE:factorial(1),
    timer:sleep(10),
    [{total, 5, Acc2, Acc2}] = tr:sorted_call_stat(fun(_) -> total end),
    tr:stop_tracing().

tree_total(_Config) ->
    %% Check that acc and own times are equal for a branching call tree
    trace_fib3(),
    [{total, 5, Acc, Acc}] = tr:sorted_call_stat(fun(_) -> total end),
    ?assert(Acc > 0).

simple_total_with_messages(_Config) ->
    _Traces = trace_wait_and_reply(),
    [{total, 1, Acc1, Acc1}] = tr:sorted_call_stat(fun(_) -> total end).

acc_and_own_for_recursion(_Config) ->
    tr:trace([{?MODULE, sleepy_factorial, 1}]),
    ?MODULE:sleepy_factorial(2),
    wait_for_traces(6),
    tr:stop_tracing(),
    KeyF = fun(#tr{data = [Arg]}) -> Arg end,
    Stat = tr:sorted_call_stat(KeyF),
    ct:pal("Stat: ~p~n", [Stat]),
    [{2, 1, Acc2, Own2},
     {1, 1, Acc1, Own1},
     {0, 1, Acc0, Acc0}] = Stat,
    ?assertEqual(Acc2, Own2 + Own1 + Acc0),
    ?assertEqual(Acc1, Own1 + Acc0),

    %% Test options
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => all})),
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => complete})),
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => return})),
    ?assertEqual([], tr:sorted_call_stat(KeyF, #{filter => exception})),
    ?assertEqual(ok, tr:print_sorted_call_stat(KeyF, #{filter => exception})).

acc_and_own_for_recursion_with_exception(_Config) ->
    tr:trace([{?MODULE, bad_factorial, 1}]),
    ?assertError(_, ?MODULE:bad_factorial(2)),
    wait_for_traces(6),
    tr:stop_tracing(),
    KeyF = fun(#tr{data = [Arg]}) -> Arg end,
    Stat = tr:sorted_call_stat(KeyF),
    ct:pal("Stat: ~p~n", [Stat]),
    [{2, 1, Acc2, Own2},
     {1, 1, Acc1, Own1},
     {0, 1, Acc0, Acc0}] = Stat,
    ?assertEqual(Acc2, Own2 + Own1 + Acc0),
    ?assertEqual(Acc1, Own1 + Acc0),

    %% Test options
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => all})),
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => complete})),
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => exception})),
    ?assertEqual([], tr:sorted_call_stat(KeyF, #{filter => return})).

acc_and_own_for_mixed_outcomes(_Config) ->
    tr:trace([{?MODULE, catch_failure, 0},
              {?MODULE, fail_after_factorial, 0},
              {?MODULE, sleepy_factorial, 1}]),
    ok = ?MODULE:catch_failure(),
    wait_for_traces(6),
    tr:stop_tracing(),
    [#tr{event = call, mfa = {_, catch_failure, 0}, ts = T1},
     #tr{event = call, mfa = {_, fail_after_factorial, 0}, ts = T2},
     #tr{event = call, mfa = {_, sleepy_factorial, 1}, ts = T3},
     #tr{event = return, mfa = {_, sleepy_factorial, 1}, ts = T4},
     #tr{event = exception, mfa = {_, fail_after_factorial, 0}, ts = T5},
     #tr{event = return, mfa = {_, catch_failure, 0}, ts = T6}] = tr:select(),
    Duration = T6 - T1,
    Call1Own = (T2 - T1) + (T6 - T5),
    Call1 = {1, Duration, Call1Own}, % returned
    Call2 = {1, T5 - T2, (T3 - T2) + (T5 - T4)}, % raised exception
    Call3 = {1, T4 - T3, T4 - T3}, % returned

    ByFunction = fun(#tr{mfa = {_, F, _}}) -> F end,
    Returned = #{catch_failure => Call1, sleepy_factorial => Call3},
    All = Returned#{fail_after_factorial => Call2},
    ?assertEqual(All, tr:call_stat(ByFunction, #{filter => all})),
    ?assertEqual(All, tr:call_stat(ByFunction, #{filter => complete})),
    ?assertEqual(Returned, tr:call_stat(ByFunction, #{filter => return})),
    ?assertEqual(#{fail_after_factorial => Call2}, tr:call_stat(ByFunction, #{filter => exception})),

    ByTotal = fun(_) -> total end,
    Total = #{total => {3, Duration, Duration}},
    ?assertEqual(Total, tr:call_stat(ByTotal, #{filter => all})),
    ?assertEqual(Total, tr:call_stat(ByTotal, #{filter => complete})),
    ?assertEqual(#{total => {2, Duration, Call1Own + (T4 - T3)}},
                 tr:call_stat(ByTotal, #{filter => return})),
    ?assertEqual(#{total => Call2}, tr:call_stat(ByTotal, #{filter => exception})).

acc_and_own_for_unfinished_parent(_Config) ->
    tr:trace([{?MODULE, factorial_and_wait, 1}, {?MODULE, sleepy_factorial, 1},
              {?MODULE, wait_and_reply, 1}]),
    Pid = spawn_link(?MODULE, factorial_and_wait, [self()]),
    receive {started, Pid} -> ok end,
    wait_for_traces(4),
    tr:stop_tracing(),
    Pid ! reply,
    receive {finished, Pid} -> ok end,
    [#tr{pid = Pid, event = call, mfa = {_, factorial_and_wait, 1}, ts = T1},
     #tr{pid = Pid, event = call, mfa = {_, sleepy_factorial, 1}, ts = T2},
     #tr{pid = Pid, event = return, mfa = {_, sleepy_factorial, 1}, ts = T3},
     #tr{pid = Pid, event = call, mfa = {_, wait_and_reply, 1}, ts = T4}] = tr:select(),
    Duration = T4 - T1,
    Parent = {1, Duration, (T2 - T1) + (T4 - T3)},
    Child = {1, T3 - T2, T3 - T2},

    ByFunction = fun(#tr{mfa = {_, F, _}}) -> F end,
    All = #{factorial_and_wait => Parent, sleepy_factorial => Child, wait_and_reply => {1, 0, 0}},
    ?assertEqual(All, tr:call_stat(ByFunction, #{filter => all})),
    ?assertEqual(#{sleepy_factorial => Child}, tr:call_stat(ByFunction, #{filter => complete})),
    ?assertEqual(#{sleepy_factorial => Child}, tr:call_stat(ByFunction, #{filter => return})),
    ?assertEqual(#{}, tr:call_stat(ByFunction, #{filter => exception})),

    %% The completed child contributes even while its parent shares the key and remains open.
    ByTotal = fun(_) -> total end,
    ?assertEqual(#{total => {3, Duration, Duration}}, tr:call_stat(ByTotal, #{filter => all})),
    ?assertEqual(#{total => Child}, tr:call_stat(ByTotal, #{filter => complete})),
    ?assertEqual(#{total => Child}, tr:call_stat(ByTotal, #{filter => return})),
    ?assertEqual(#{}, tr:call_stat(ByTotal, #{filter => exception})).

acc_and_own_for_indirect_recursion(_Config) ->
    tr:trace([?MODULE]),
    ?MODULE:factorial_with_helper(2),
    wait_for_traces(10),
    tr:stop_tracing(),
    Traces = ets:tab2list(trace),
    ct:pal("~p~n", [Traces]),
    [#tr{event = call, mfa = {_, factorial_with_helper, 1}, data = [2], ts = T1},
     #tr{event = call, mfa = {_, factorial_helper, 1}, data = [2], ts = T2},
     #tr{event = call, mfa = {_, factorial_with_helper, 1}, data = [1], ts = T3},
     #tr{event = call, mfa = {_, factorial_helper, 1}, data = [1], ts = T4},
     #tr{event = call, mfa = {_, factorial_with_helper, 1}, data = [0], ts = T5},
     #tr{event = return, mfa = {_, factorial_with_helper, 1}, data = 1, ts = T6},
     #tr{event = return, mfa = {_, factorial_helper, 1}, data = 1, ts = T7},
     #tr{event = return, mfa = {_, factorial_with_helper, 1}, data = 1, ts = T8},
     #tr{event = return, mfa = {_, factorial_helper, 1}, data = 2, ts = T9},
     #tr{event = return, mfa = {_, factorial_with_helper, 1}, data = 2, ts = T10}] = Traces,
    Stat = tr:sorted_call_stat(fun(#tr{mfa = {_, factorial_with_helper, _}, data = Args}) -> Args end),
    ct:pal("Stat: ~p~n", [Stat]),
    [{[2], 1, Acc1, Own1},
     {[1], 1, Acc2, Own2},
     {[0], 1, Acc3, Acc3}] = Stat,
    ?assertEqual(Acc1, T10 - T1),
    ?assertEqual(Own1, (T2 - T1) + (T10 - T9)),
    ?assertEqual(Acc2, T8 - T3),
    ?assertEqual(Own2, (T4 - T3) + (T8 - T7)),
    ?assertEqual(Acc3, T6 - T5),
    FStat = tr:sorted_call_stat(fun(#tr{mfa = {_, F, _}}) -> F end),
    ct:pal("FStat: ~p~n", [FStat]),
    [{factorial_with_helper, 3, Acc1, OwnF1},
     {factorial_helper, 2, AccF2, OwnF2}] = FStat,
    ?assertEqual(AccF2, T9 - T2),
    ?assertEqual(OwnF1, Own1 + Own2 + Acc3),
    ?assertEqual(OwnF2, (T3 - T2) + (T5 - T4) + (T7 - T6) + (T9 - T8)).

interleave(_Config) ->
    {P1, P2} = trace_interleaved(),
    [#tr{pid = P1, event = call, ts = T1},
     #tr{pid = P2, event = call, ts = T2},
     #tr{pid = P1, event = return, ts = T3},
     #tr{pid = P2, event = return, ts = T4}] = ets:tab2list(trace),
    Stat = tr:sorted_call_stat(fun(#tr{mfa = {_, F, _}, data = Data}) -> {F, Data} end),
    ct:pal("Stat: ~p~n", [Stat]),
    Self = self(),
    [{{wait_and_reply, [Self]}, 2, DT, DT}] = Stat,
    ?assertEqual(DT, (T3 - T1) + (T4 - T2)).

call_without_return(_Config) ->
    tr:trace([?MODULE]),
    Self = self(),
    P1 = spawn_link(?MODULE, wait_and_reply, [Self]),
    receive {started, P1} -> ok end,
    wait_for_traces(1),
    tr:stop_tracing(),
    P1 ! reply,
    receive {finished, P1} -> ok end,
    [#tr{pid = P1, event = call}] = tr:select(),
    KeyF = fun(#tr{mfa = {_, F, _}, data = Data}) -> {F, Data} end,
    Stat = tr:sorted_call_stat(KeyF),
    ct:pal("Stat: ~p~n", [Stat]),
    ?assertEqual([{{wait_and_reply, [Self]}, 1, 0, 0}], Stat), % time is zero

    %% Test options
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{filter => all})),
    ?assertEqual([], tr:sorted_call_stat(KeyF, #{filter => complete})),
    ?assertEqual([], tr:sorted_call_stat(KeyF, #{filter => return})),
    ?assertEqual([], tr:sorted_call_stat(KeyF, #{filter => exception})).

return_without_call(_Config) ->
    P1 = spawn_link(?MODULE, wait_and_reply, [self()]),
    receive {started, P1} -> ok end,
    tr:trace([?MODULE]),
    P1 ! reply,
    receive {finished, P1} -> ok end,
    timer:sleep(10),
    tr:stop_tracing(),
    [] = tr:select(), % return is not registered if call was not traced
    Stat = tr:sorted_call_stat(fun(#tr{mfa = {_, F, _}, data = Data}) -> {F, Data} end),
    ct:pal("Stat: ~p~n", [Stat]),
    ?assertEqual([], Stat).

sorted_call_stat_options(_Config) ->
    Self = self(),
    Pid = spawn_wait_and_reply(self()),
    tr:trace([?MODULE]),
    Pid ! start,
    receive {started, Pid} -> ok end,
    ?MODULE:sleepy_factorial(1),
    ?MODULE:sleepy_factorial(1),
    ?MODULE:sleepy_factorial(0),
    Pid ! reply,
    receive {finished, Pid} -> ok end,
    wait_for_traces(12),
    tr:stop_tracing(),
    KeyF = fun(#tr{mfa = {_, F, _}, data = Data}) -> {F, Data} end,
    Stat = tr:sorted_call_stat(KeyF),
    [Wait, Fact1, Fact0] = Stat,
    ct:pal("Stat: ~p~n", [Stat]),
    {{wait_and_reply, [Self]}, 1, WaitT, WaitT} = Wait,
    {{sleepy_factorial, [1]}, 2, Fact1AccT, Fact1OwnT} = Fact1,
    {{sleepy_factorial, [0]}, 3, Fact0T, Fact0T} = Fact0,

    %% Check that times are as expected
    ?assert(WaitT > Fact1AccT), % sleepy_factorial(1) sleeps 4x (acc)
    ?assert(Fact1AccT > Fact0T), % sleepy_factorial(0) sleeps 3x (acc/own)
    ?assert(Fact0T > Fact1OwnT), % sleepy_factorial(1) sleeps 2x (own)

    %% Defaults
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{order => desc})),
    ?assertEqual(Stat, tr:sorted_call_stat(KeyF, #{sort_by => acc_time})),

    %% Other sorting options
    ?assertEqual([Fact0, Fact1, Wait], tr:sorted_call_stat(KeyF, #{sort_by => count})),
    ?assertEqual([Wait, Fact1, Fact0], tr:sorted_call_stat(KeyF, #{sort_by => count, order => asc})),
    ?assertEqual([Wait, Fact0, Fact1], tr:sorted_call_stat(KeyF, #{sort_by => own_time})),
    ?assertEqual([Fact1, Fact0, Wait], tr:sorted_call_stat(KeyF, #{sort_by => own_time, order => asc})),

    %% Omit the final return from wait_and_reply so only the factorial calls are complete.
    Traces = tr:filter(fun(#tr{index = I}) -> I < 12 end),
    Options = #{tab => Traces, filter => complete, sort_by => count},
    ?assertEqual([Fact0, Fact1], tr:sorted_call_stat(KeyF, Options)),
    ?assertEqual([Fact1, Fact0], tr:sorted_call_stat(KeyF, Options#{order => asc})),
    Limited = Options#{order => asc, limit => 1},
    ?assertEqual([Fact1], tr:sorted_call_stat(KeyF, Limited)),
    ?assertEqual([setelement(1, Fact1, <<"{sleepy_factorial,[1]}">>)],
                 tr:sorted_call_stat(KeyF, Limited#{key_format => {preview, 1024, 1}})),
    ?assertEqual([setelement(1, Fact1, {<<"sleepy_factorial">>, [<<"1">>]})],
                 tr:sorted_call_stat(KeyF, Limited#{key_format => {preview, 1024, 3}})),
    %% Distinct keys with identical previews still have separate statistics.
    ?assertEqual([setelement(1, Fact0, <<"...">>), setelement(1, Fact1, <<"...">>)],
                 tr:sorted_call_stat(KeyF, Options#{key_format => {preview, 3, 1}})).

dump_and_load(_Config) ->
    DumpFile = "dump",
    tr:trace([{?MODULE, factorial, 1}]),
    factorial(1),
    wait_for_traces(4),
    tr:stop_tracing(),
    BeforeDump = tr:sorted_call_stat(fun(_) -> total end),
    tr:dump(DumpFile),
    tr:load(DumpFile),
    AfterLoad = tr:sorted_call_stat(fun(_) -> total end),
    ?assertEqual(BeforeDump, AfterLoad),
    file:delete(DumpFile).

top_call_trees(_Config) ->
    tr:trace([?MODULE]),
    ?MODULE:fib(3),
    ?MODULE:fib(4),
    wait_for_traces(28),
    tr:stop_tracing(),
    N = #node{module = ?MODULE, function = fib},
    Fib0 = N#node{args = [0], result = {return, 0}},
    Fib1 = N#node{args = [1], result = {return, 1}},
    Fib2 = N#node{args = [2], children = [Fib1, Fib0], result = {return, 1}},
    Fib3 = N#node{args = [3], children = [Fib2, Fib1], result = {return, 2}},
    Complete = tr:top_call_trees(#{output => complete}),
    Reduced = tr:top_call_trees(),
    ct:pal("Top call trees (complete): ~p~n", [Complete]),
    ct:pal("Top call trees (reduced): ~p~n", [Reduced]),
    [{T0, 3, Fib0}] = Complete -- Reduced,
    [{T3, 2, Fib3}, {T2, 3, Fib2}, {T1, 5, Fib1}] = lists:keysort(2, Reduced),
    ?assert(T2 + T3 > T1),
    ?assert(T2 > T0).

top_call_trees_with_messages(_Config) ->
    _Traces = trace_wait_and_reply(),
    [{_T, 1, #node{module = ?MODULE, function = wait_and_reply,
                   args = [_], result = {return, {finished, _}}}}] =
         tr:top_call_trees(#{min_count => 1}).

%% Helpers

trace_fib3() ->
    MFA = {?MODULE, fib, 1},
    tr:trace([MFA]),
    fib(3),
    wait_for_traces(10),
    tr:stop_tracing(),
    [#tr{index = 1, event = call, mfa = MFA, data = [3]},
     #tr{index = 2, event = call, mfa = MFA, data = [2]},
     #tr{index = 3, event = call, mfa = MFA, data = [1]},
     #tr{index = 4, event = return, mfa = MFA, data = 1},
     #tr{index = 5, event = call, mfa = MFA, data = [0]},
     #tr{index = 6, event = return, mfa = MFA, data = 0},
     #tr{index = 7, event = return, mfa = MFA, data = 1},
     #tr{index = 8, event = call, mfa = MFA, data = [1]},
     #tr{index = 9, event = return, mfa = MFA, data = 1},
     #tr{index = 10, event = return, mfa = MFA, data = 2}] = tr:select().

trace_wait_and_reply() ->
    Self = self(),
    Pid = spawn_wait_and_reply(Self),
    MFA = {?MODULE, wait_and_reply, 1},
    tr:trace(#{modules => [MFA], pids => [Pid], msg => all}),
    Pid ! start,
    receive {started, Pid} -> ok end,
    Pid ! reply,
    receive {finished, Pid} -> ok end,
    wait_for_traces(5),
    tr:stop_tracing(),
    [#tr{index = 1, pid = Pid, event = call, mfa = MFA, data = [Self]},
     #tr{index = 2, pid = Pid, event = send, data = {started, Pid}, info = {Self, true}},
     #tr{index = 3, pid = Pid, event = recv, data = reply},
     #tr{index = 4, pid = Pid, event = send, data = {finished, Pid}, info = {Self, true}},
     #tr{index = 5, pid = Pid, event = return, mfa = MFA, data = {finished, Pid}}
    ] = tr:select().

trace_interleaved() ->
    tr:trace([?MODULE]),
    Self = self(),
    P1 = spawn_link(?MODULE, wait_and_reply, [Self]),
    receive {started, P1} -> ok end,
    P2 = spawn_link(?MODULE, wait_and_reply, [Self]),
    receive {started, P2} -> ok end,
    P1 ! reply,
    receive {finished, P1} -> ok end,
    P2 ! reply,
    receive {finished, P2} -> ok end,
    wait_for_traces(4),
    tr:stop_tracing(),
    {P1, P2}.

factorial(N) when N > 0 -> N * factorial(N - 1);
factorial(0) -> 1.

async_factorial() ->
    receive
        {do_factorial, N, From} ->
            Res = ?MODULE:factorial(N),
            From ! {ok, Res},
            async_factorial();
        stop -> ok
    end.

sleepy_factorial(N) when N > 0 ->
    timer:sleep(1),
    N * sleepy_factorial(N-1);
sleepy_factorial(0) ->
    timer:sleep(1),
    1.

-spec bad_factorial(integer()) -> no_return().
bad_factorial(N) when N > 0 ->
    timer:sleep(1),
    N * bad_factorial(N - 1).

catch_failure() ->
    try fail_after_factorial()
    catch error:failed -> ok
    end.

fail_after_factorial() ->
    sleepy_factorial(0),
    error(failed).

factorial_and_wait(Sender) ->
    sleepy_factorial(0),
    timer:sleep(1), % Ensure the parent has measurable own time.
    wait_and_reply(Sender).

factorial_with_helper(N) when N > 0 ->
    timer:sleep(1),
    factorial_helper(N);
factorial_with_helper(0) ->
    timer:sleep(1),
    1.

factorial_helper(N) -> N * factorial_with_helper(N - 1).

fib(N) when N > 1 -> fib(N - 1) + fib(N - 2);
fib(1) -> 1;
fib(0) -> 0.

spawn_wait_and_reply(Sender) ->
    spawn_link(fun() ->
                   receive start -> ok end,
                   wait_and_reply(Sender)
               end).

wait_and_reply(Sender) ->
    Sender ! {started, self()},
    receive reply -> ok end,
    Sender ! {finished, self()}.

log(#{msg := {Format, Args}, level := Level}, #{config := Pid}) when is_list(Format) ->
    Pid ! {Level, lists:flatten(io_lib:format(Format, Args))};
log(_Event, _Config) ->
    ok.

%% Helper for new_children tests
spawner_loop(Parent) ->
    Parent ! {spawner_ready, self()},
    spawner_loop_ready(Parent).

spawner_loop_ready(Parent) ->
    receive
        {spawn_child, Id} ->
            Child = spawn_link(fun() ->
                                   ?MODULE:traced_child_fun(Id),
                                   receive after infinity -> ok end
                               end),
            Parent ! {child_spawned, Child, Id},
            spawner_loop_ready(Parent);
        stop ->
            ok
    end.

traced_child_fun(N) ->
    N.
