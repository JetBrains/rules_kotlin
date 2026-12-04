"""Tests for the tag that takes a target out of the incremental compilation."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("//kotlin:jvm.bzl", "kt_jvm_library")
load("//src/test/starlark:case.bzl", "suite")
load(":util.bzl", "values_for_flag_of")

_FLAG = "--incremental_compilation_incompatible"

def _incompatible_assertion(env, target):
    action = env.expect.that_target(target).action_named("KotlinCompile")
    values_for_flag_of(action, _FLAG).contains_exactly(["true"])

def _compatible_assertion(env, target):
    action = env.expect.that_target(target).action_named("KotlinCompile")
    values_for_flag_of(action, _FLAG).contains_exactly([])

def _make_tag_test(tags, assertion):
    def _case(test):
        library = test.got(
            kt_jvm_library,
            name = "library",
            srcs = [
                test.artifact(
                    name = "library.kt",
                ),
            ],
            tags = tags,
        )

        analysis_test(
            name = test.name,
            impl = assertion,
            target = library,
        )

    return _case

def incremental_compilation_tests(name):
    suite(
        name,
        tagged_target_is_incompatible = _make_tag_test(
            ["kt_incremental_compilation_incompatible"],
            _incompatible_assertion,
        ),
        target_without_the_tag_is_compatible = _make_tag_test(
            [],
            _compatible_assertion,
        ),
    )
