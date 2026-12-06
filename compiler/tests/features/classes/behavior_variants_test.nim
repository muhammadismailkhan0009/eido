import std/[unittest, strutils]
import support/[compiler_test_support, feature_test_support]
import diagnostics/errors

## Checks that an invalid behavior fixture produces the expected diagnostic.
proc rejects(source, diagnostic: string) =
  try:
    discard analyzeSource(source & "\nfunction main() {}")
    check false
  except CompilerError as error:
    check diagnostic in error.msg

suite "Behavior compartments":
  test "qualified fields, mutation, static factories and class-wide interface dispatch":
    let source = """
      interface Account {
        function deposit(Int amount);
        function getBalance() returns Int;
      }
      class Bank implements Account {
        behavior funds {
          Int balance;
          function getBalance() returns Int { return self.funds.balance; }
        }
        behavior operations uses funds {
          function deposit(Int amount) {
            set self.funds.balance = self.funds.balance + amount;
          }
        }
        behavior factories {
          function create(Int initial) returns Bank {
            return Bank { funds.balance = initial; };
          }
        }
      }
      function doWork(Account account) returns Int {
        account.deposit(20);
        return account.getBalance();
      }
      function main() returns Int {
        var account = Bank.factories.create(100);
        account.operations.deposit(3);
        return doWork(account);
      }
    """
    check runFeatureSource(source, "behavior_interface") == "123"

  test "qualified static members, generic specialization and class invariants":
    let source = """
      class Box<T> {
        behavior data {
          T value;
          function get() returns T { return self.data.value; }
        }
      }
      class Counter {
        behavior shared {
          Int Counter.count = 0;
        }
        behavior changes uses shared {
          function increment() {
            set Counter.shared.count = Counter.shared.count + 1;
          }
        }
        behavior data {
          Box<Int> box;
          function read() returns Int { return self.data.box.data.get(); }
        }
        invariant { self.data.box.data.get() >= 0; }
      }
      function main() returns Int {
        Counter.changes.increment();
        var counter = Counter { data.box = Box<Int> { data.value = 41; }; };
        return counter.data.read() + Counter.shared.count;
      }
    """
    check runFeatureSource(source, "behavior_static_generic") == "42"

  test "inherited interface contracts rebind to qualified concrete members":
    let source = """
      interface Account {
        function available() returns Int;
        function debit(Int amount) {
          require { amount <= self.available(); }
        }
      }
      class Bank implements Account {
        behavior funds {
          Int balance;
          function available() returns Int { return self.funds.balance; }
        }
        behavior debitOperations uses funds {
          function debit(Int amount) {
            set self.funds.balance = self.funds.balance - amount;
          }
        }
      }
      function main() returns Int {
        var bank = Bank { funds.balance = 50; };
        bank.debitOperations.debit(8);
        return bank.funds.available();
      }
    """
    check runFeatureSource(source, "behavior_inherited_contract") == "42"

  test "unqualified and missing dependency accesses are rejected":
    rejects("class C { behavior a { Int x; function get() returns Int { return self.x; } } }",
      "must be qualified by behavior 'a'")
    rejects("class C { behavior a { Int x; } behavior b { function get() returns Int { return self.a.x; } } }",
      "requires uses a")
    rejects("class C { behavior a { Int x; } behavior b { function get(C other) returns Int { return other.a.x; } } }",
      "requires uses a")
    rejects("class C { behavior a { Int C.x = 1; } behavior b { function get() returns Int { return C.a.x; } } }",
      "requires uses a")
    rejects("class C { behavior a { Int x; } behavior b { function get() returns Int { return self.b.x; } } }",
      "must be qualified by behavior 'a'")

  test "invalid declarations are rejected":
    rejects("class C { Int x; }", "must belong to a behavior")
    rejects("class C { function get() returns Int { return 1; } }", "must belong to a behavior")
    rejects("class C<T> { behavior a uses missing { T x; } }", "unknown behavior dependency")
    rejects("class C { behavior a { Int x; } Int y; }", "must belong to a behavior")
    rejects("class C { behavior a { Int x; } function get() returns Int { return 1; } }",
      "must belong to a behavior")
    rejects("class C { behavior a uses missing { Int x; } }", "unknown behavior dependency")
    rejects("class C { behavior a { Int x; } behavior a { Int y; } }", "duplicate behavior")
    rejects("class C { behavior a { behavior b { Int x; } } }", "nested behaviors")

  test "circular permissions do not execute or initialize behavior blocks":
    let source = """
      class Cycle {
        behavior a uses b {
          Int value;
          function get() returns Int { return self.b.read(); }
        }
        behavior b uses a {
          function read() returns Int { return self.a.value; }
        }
      }
      function main() returns Int {
        var item = Cycle { a.value = 42; };
        return item.a.get();
      }
    """
    check runFeatureSource(source, "behavior_cycle") == "42"
