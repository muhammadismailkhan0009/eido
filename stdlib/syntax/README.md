# Optional syntax libraries

These providers are embedded in the compiler's SDK catalog as build-machine
Eido syntax sources, not target-language declarations. They do not run or
modify parsing unless a module activates them and the compiler invocation
explicitly trusts them. The four providers are independent; enable only the
ones required. Notation is experimental.

Example module.yaml:

    module: application
    sources: [.]
    syntaxImports:
      - eido.stdlib.syntax.types
      - eido.stdlib.syntax.lambda
      - eido.stdlib.syntax.pipeline
      - eido.stdlib.syntax.concurrency

Example CLI invocation:

    eido run module.yaml \
      --trust-syntax=eido.stdlib.syntax.types \
      --trust-syntax=eido.stdlib.syntax.lambda \
      --trust-syntax=eido.stdlib.syntax.pipeline \
      --trust-syntax=eido.stdlib.syntax.concurrency

## Types

- Maybe[Int] is Int?.
- Callable[Int, Int] => Int is function(Int, Int) returns Int.
- Callable[Int] is function(Int), with no result.
- Maybe[Callable[Int] => Int] is an optional function reference.
- Nested forms work in core generic type arguments and declared types.

## Lambda

- lambda (x) => x * x
- lambda [offset = base] (x) => x + offset
- lambda [c = ref counter] (x) => c.value + x

An expected structural function signature or single-method interface supplies
parameter types. Capturing closures use interface implementations and class
captures obey copy/ref. No inferred signature without context or arbitrary
block-bodied lambdas yet.

## Pipeline

    var result = 3 |> twice |> plusOne;

The infix operator is left-associative. Each right operand is a captured
function identifier. It lowers to ordinary calls, with no new runtime ABI.

## Concurrency

    var task = Tasks<Int>.cpu(runtime, spawn [calculate(10, 20)]);
    var outcome = task.join();

spawn creates a task body from a resolved ordinary top-level call. Arguments
are captured before execution, and normal results are wrapped as successful
TaskResult values. The surrounding Tasks API still controls runtime,
scheduling and joining. This notation is not an independent submission API
and does not infer a runtime. Existing adapter restrictions apply.

The compiler does not sandbox native extension workers. Embedded providers
still require explicit trust. LSP clients may provide trustedSyntaxModules in
initializationOptions. VS Code exposes eido.syntax.trustedModules in user
settings; workspace settings cannot authorize native workers, and the workspace
must itself be trusted. Restart the language server after changing trust.
Formatting in syntax-enabled modules conservatively adjusts indentation,
preserving custom token adjacency, strings and comments. Full custom grammar
formatting and expansion-stack debugging are deferred. Generated-code
diagnostics identify the qualified extension rule at the invocation site;
spliced input retains its original source location. Extension authors can
use MacroHost.reject("reason") to report a bounded compile-time error.
