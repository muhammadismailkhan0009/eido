import std/unittest
import support/feature_test_support

import support/feature_batch_support

suite "Class copy/ref execution":
  test "native cases group 1":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(name: "ref local preserves the same object identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var alias = ref account;
        alias.operations.withdraw(30);
        return account.operations.value();
      }
    """, expected: "70"),
      NativeFeatureCase(name: "copy local creates a detached object", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var detached = copy account;
        detached.operations.withdraw(30);
        return account.operations.value() * 1000 + detached.operations.value();
      }
    """, expected: "100070"),
      NativeFeatureCase(name: "class parameter preserves caller identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      function charge(Account account, Int amount) {
        account.operations.withdraw(amount);
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        charge(account, 20);
        return account.operations.value();
      }
    """, expected: "80"),
    ], "class_copy_ref_execution_1")
    check results.len == 3
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

  test "native cases group 2":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(name: "construction fields choose ref or detached copy explicitly", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      class Pair {
        behavior operations {
          Account shared;
          Account detached;
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var pair = Pair {
          operations.shared = ref account;
          operations.detached = copy account;
        };
        pair.operations.shared.operations.withdraw(10);
        pair.operations.detached.operations.withdraw(20);
        return account.operations.value() * 10000 +
          pair.operations.shared.operations.value() * 100 +
          pair.operations.detached.operations.value();
      }
    """, expected: "909080"),
      NativeFeatureCase(name: "copy recursively detaches nested class state", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      class Customer {
        behavior operations {
          Account account;
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var customer = Customer { operations.account = ref account; };
        var detached = copy customer;
        detached.operations.account.operations.withdraw(20);
        return account.operations.value() * 1000 + detached.operations.account.operations.value();
      }
    """, expected: "100080"),
      NativeFeatureCase(name: "copy preserves sharing inside the detached graph", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      class Pair {
        behavior operations {
          Account first;
          Account second;
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var pair = Pair {
          operations.first = ref account;
          operations.second = ref account;
        };
        var detached = copy pair;
        detached.operations.first.operations.withdraw(20);
        return account.operations.value() * 1000 + detached.operations.second.operations.value();
      }
    """, expected: "100080"),
    ], "class_copy_ref_execution_2")
    check results.len == 3
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

  test "native cases group 3":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(name: "copy preserves cycles inside the detached graph", source: """
      class Node {
        behavior operations {
          Node? next;
          Int value;
          function link(Node other) { set self.operations.next = ref other; }
          function bump() { set self.operations.value = self.operations.value + 1; }
        }
      }

      function main() returns Int {
        var left = Node { operations.next = none; operations.value = 1; };
        var right = Node { operations.next = none; operations.value = 2; };
        left.operations.link(right);
        right.operations.link(left);
        var detached = copy left;
        if detached.operations.next exists {
          if detached.operations.next.operations.next exists {
            detached.operations.next.operations.next.operations.bump();
          }
        }
        return left.operations.value * 100 + detached.operations.value;
      }
    """, expected: "102"),
      NativeFeatureCase(name: "copy memo grows and resets between operations", source: """
      class Node {
        behavior operations {
          Node? next;
          Int value;
          function link(Node other) { set self.operations.next = ref other; }
          function sum() returns Int {
            if self.operations.next exists { return self.operations.value + self.operations.next.operations.sum(); }
            return self.operations.value;
          }
        }
      }

      function main() returns Int {
        var one = Node { operations.next = none; operations.value = 1; };
        var two = Node { operations.next = none; operations.value = 2; };
        var three = Node { operations.next = none; operations.value = 3; };
        var four = Node { operations.next = none; operations.value = 4; };
        var five = Node { operations.next = none; operations.value = 5; };
        var six = Node { operations.next = none; operations.value = 6; };
        one.operations.link(two);
        two.operations.link(three);
        three.operations.link(four);
        four.operations.link(five);
        five.operations.link(six);
        var firstCopy = copy one;
        var secondCopy = copy one;
        return firstCopy.operations.sum() * 100 + secondCopy.operations.sum();
      }
    """, expected: "2121"),
    ], "class_copy_ref_execution_3")
    check results.len == 2
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

suite "Class return detachment execution":
  test "mutate original then return detached snapshot":
    let source = """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) {
            set self.operations.balance = self.operations.balance - amount;
          }
          function value() returns Int { return self.operations.balance; }
        }
      }

      function modify(Account account) returns Account {
        account.operations.withdraw(10);
        var modifiedAccount = copy account;
        return modifiedAccount;
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var outcome = modify(account);
        outcome.operations.withdraw(20);
        return account.operations.value() * 1000 + outcome.operations.value();
      }
    """

    check runFeatureSource(source, "mutate_then_snapshot") == "90070"

suite "Class relation boundary execution":
  test "native cases group 1":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(name: "copy and ref may bind an existing class-valued field", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) { set self.operations.balance = self.operations.balance - amount; }
          function value() returns Int { return self.operations.balance; }
        }
      }
      class Order { behavior operations { Account account; } }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        var order = Order { operations.account = ref account; };
        var alias = ref order.operations.account;
        var detached = copy order.operations.account;
        alias.operations.withdraw(10);
        detached.operations.withdraw(20);
        return account.operations.value() * 10000 +
          order.operations.account.operations.value() * 100 + detached.operations.value();
      }
    """, expected: "909080"),
      NativeFeatureCase(name: "class-valued static method parameter preserves caller identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) { set self.operations.balance = self.operations.balance - amount; }
          function value() returns Int { return self.operations.balance; }
        }
      }
      class Charger {
        behavior operations {
          function charge(Account account, Int amount) {
            account.operations.withdraw(amount);
          }
        }
      }

      function main() returns Int {
        var account = Account { operations.balance = 100; };
        Charger.operations.charge(account, 25);
        return account.operations.value();
      }
    """, expected: "75"),
      NativeFeatureCase(name: "detached callable result may flow into construction and set", source: """
      class Account {
        behavior operations {
          Int balance;
          function value() returns Int { return self.operations.balance; }
        }
      }
      class Holder { behavior operations { Account account; } }

      function create(Int balance) returns Account {
        return Account { operations.balance = balance; };
      }

      function main() returns Int {
        var holder = Holder { operations.account = create(40); };
        var account = Account { operations.balance = 10; };
        set account = create(70);
        return holder.operations.account.operations.value() * 100 + account.operations.value();
      }
    """, expected: "4070"),
    ], "class_relation_boundary_execution_1")
    check results.len == 3
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

suite "Class relationship mutation execution":
  test "native cases group 1":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(name: "set ref rebinds a class local to existing identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) { set self.operations.balance = self.operations.balance - amount; }
          function value() returns Int { return self.operations.balance; }
        }
      }
      function main() returns Int {
        var first = Account { operations.balance = 100; };
        var current = Account { operations.balance = 5; };
        set current = ref first;
        current.operations.withdraw(20);
        return first.operations.value();
      }
    """, expected: "80"),
      NativeFeatureCase(name: "set copy rebinds a class local to detached identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) { set self.operations.balance = self.operations.balance - amount; }
          function value() returns Int { return self.operations.balance; }
        }
      }
      function main() returns Int {
        var first = Account { operations.balance = 100; };
        var current = Account { operations.balance = 5; };
        set current = copy first;
        current.operations.withdraw(20);
        return first.operations.value() * 1000 + current.operations.value();
      }
    """, expected: "100080"),
      NativeFeatureCase(name: "set self field ref preserves supplied identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) { set self.operations.balance = self.operations.balance - amount; }
          function value() returns Int { return self.operations.balance; }
        }
      }
      class Holder {
        behavior operations {
          Account account;
          function replace(Account other) { set self.operations.account = ref other; }
        }
      }
      function main() returns Int {
        var first = Account { operations.balance = 10; };
        var second = Account { operations.balance = 100; };
        var holder = Holder { operations.account = ref first; };
        holder.operations.replace(second);
        holder.operations.account.operations.withdraw(20);
        return second.operations.value();
      }
    """, expected: "80"),
    ], "class_relationship_mutation_execution_1")
    check results.len == 3
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected

  test "native cases group 2":
    let results = runNativeFeatureBatch(@[
      NativeFeatureCase(name: "set self field copy detaches supplied identity", source: """
      class Account {
        behavior operations {
          Int balance;
          function withdraw(Int amount) { set self.operations.balance = self.operations.balance - amount; }
          function value() returns Int { return self.operations.balance; }
        }
      }
      class Holder {
        behavior operations {
          Account account;
          function replace(Account other) { set self.operations.account = copy other; }
        }
      }
      function main() returns Int {
        var first = Account { operations.balance = 10; };
        var second = Account { operations.balance = 100; };
        var holder = Holder { operations.account = ref first; };
        holder.operations.replace(second);
        holder.operations.account.operations.withdraw(20);
        return second.operations.value() * 1000 + holder.operations.account.operations.value();
      }
    """, expected: "100080"),
      NativeFeatureCase(name: "set self field accepts fresh and detached callable results", source: """
      class Account {
        behavior operations {
          Int balance;
          function value() returns Int { return self.operations.balance; }
        }
      }
      class Holder {
        behavior operations {
          Account account;
          function replaceFresh(Int balance) {
            set self.operations.account = Account { operations.balance = balance; };
          }
          function replaceCall(Int balance) {
            set self.operations.account = create(balance);
          }
        }
      }
      function create(Int balance) returns Account {
        return Account { operations.balance = balance; };
      }
      function main() returns Int {
        var holder = Holder { operations.account = Account { operations.balance = 1; }; };
        holder.operations.replaceFresh(40);
        var first = holder.operations.account.operations.value();
        holder.operations.replaceCall(70);
        return first * 100 + holder.operations.account.operations.value();
      }
    """, expected: "4070"),
    ], "class_relationship_mutation_execution_2")
    check results.len == 2
    for item in results:
      checkpoint(item.name)
      check item.actual == item.expected
