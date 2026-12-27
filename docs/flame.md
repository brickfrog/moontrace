# Flame Export

`brickfrog/moontrace/flame` provides an opt-in folded-stack exporter for
flamegraph and flamechart tools such as `inferno-flamegraph` and Brendan Gregg's
`flamegraph.pl`.

Install the exporter's `on_closed` callback with
`@moontrace.set_span_completion_handler` to take one snapshot per completed
span. To combine it with an observer that needs earlier lifecycle events,
pass both to `compose_span_observers` and install with `set_span_observer`.
On `flush()` it reconstructs stacks from parent IDs within each trace, sums
the self times of identical stacks, sorts the lines and clears the buffer.
It omits stacks with zero self time and replaces semicolons and ASCII
whitespace in frame names with underscores.

## Parallel spans

Self time is the wall time in a span that no direct child covers. The exporter
clips each child to the parent's half-open time window, then counts overlapping
parts once. Each child keeps its own time, even if it finishes after the parent.

For example, a request runs from 0 to 100 ms. A model call runs from 0 to
50 ms and a search runs from 30 to 80 ms. Those calls overlap for 20 ms,
so together they cover 80 ms of the request. The folded output is

```text
request 20
request;model 50
request;search 50
```

The weights here add up to 120 ms because the calls ran in parallel. Use the
parent's duration for end-to-end latency. The weights measure elapsed time
and cannot distinguish waiting from CPU work.

Completion order does not matter within one batch. Flush after the whole
trace has finished when possible. Children missing from the batch cannot
reduce a parent's self time, and a span without its parent starts a new stack.

## Export and render

```moonbit
let exp = @flame.flame_exporter(output=fn(folded) { println(folded) })
@moontrace.set_span_completion_handler(exp.span_observer().on_closed)

let root = @moontrace.span("request")
root.enter()
let child = @moontrace.child_span(root, "db query")
child.enter()
child.exit()
root.exit()

exp.flush()
@moontrace.clear_span_observer()
```

Write the folded output from your application to a file, then render it with your
flamegraph tool. Replace `path/to/your/app` with your executable package path;
this repository does not provide a `src/cmd/main` executable:

```sh
moon run path/to/your/app --target native > trace.folded
inferno-flamegraph trace.folded > flame.svg
```

The same folded file works with `flamegraph.pl`:

```sh
moon run path/to/your/app --target native > trace.folded
flamegraph.pl trace.folded > flame.svg
```
