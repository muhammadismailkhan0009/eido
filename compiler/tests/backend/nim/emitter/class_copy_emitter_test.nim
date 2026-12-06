import std/[strutils, unittest]
import support/compiler_test_support
import stdlib/builtin_sources

suite "Class copy emission":
  test "copy memo runtime owns scratch backing through Storage":
    check "Storage<Byte>.memory.allocateRaw(" in BuiltinCopyRuntimeSource
    check "Storage<Int>.memory.view(" in BuiltinCopyRuntimeSource
    check "Storage<Byte>.memory.compilerReleaseNativeAddress(" in BuiltinCopyRuntimeSource
    check "seq[" notin BuiltinCopyRuntimeSource
    check "CopyRuntime.memo.memoAddress" notin BuiltinCopyRuntimeSource

  test "emits a generated copier and copy call":
    let source = """
      class Account { behavior operations { Int balance; } }

      function main() {
        var account = Account { operations.balance = 100; };
        var detached = copy account;
      }
    """

    let generated = emitSource(source)

    check "proc eido_copy_Account(" in generated
    check "eido_copy_Account(eido_local_0_account)" in generated
    check "eido_copy_memo_begin()" in generated
    check "eido_copy_memo_lookup(" in generated
    check "eido_copy_memo_remember(" in generated
    check "defer: eido_copy_memo_end(memo)" in generated
    check "seq[tuple" notin generated
    check "let memo = eido_copy_memo_begin()" in generated

  test "recursively copies class-valued fields":
    let source = """
      class Account { behavior operations { Int balance; } }
      class Order { behavior operations { Account account; } }

      function main() {
        var account = Account { operations.balance = 100; };
        var order = Order { operations.account = ref account; };
        var detached = copy order;
      }
    """

    let generated = emitSource(source)

    check "eido_copy_Account_internal(memo: int64, source:" in generated
    check "eido_copy_Order_internal(memo: int64, source:" in generated
    check "eido_set_Order_account(result, eido_copy_Account_internal(memo, " in generated
    check "context:" notin generated
    check ".add((source:" notin generated
