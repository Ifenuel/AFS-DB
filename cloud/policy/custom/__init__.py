# This file is not optional.
#
# Checkov's external check loader walks the directory and refuses any folder
# that has no __init__.py, logging it at INFO level, which is invisible in
# normal output. Without this file the two house rules below are silently
# ignored and the policy gate reports a clean run that checked nothing.
#
# This is the reason cloud/policy/run_policy_gate.sh asserts that CKV_AWS_9001 and
# CKV_AWS_9002 actually appear in the output.
