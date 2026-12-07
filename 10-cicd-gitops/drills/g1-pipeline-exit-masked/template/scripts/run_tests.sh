#!/usr/bin/env bash
# Stand-in for the test runner. Fails when TESTS_FAIL=1.
touch "${STAGE_MARKS:-.}/tests.ran"
echo "collected 48 items"
if [ "${TESTS_FAIL:-0}" = 1 ]; then
    echo "FAILED tests/test_reconcile.py::test_settlement_rounding - AssertionError: 10.01 != 10.00"
    echo "========= 1 failed, 47 passed in 3.21s ========="
    exit 1
fi
echo "========= 48 passed in 3.18s ========="
