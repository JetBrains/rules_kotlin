package examples.kmp.shared

import kotlinx.coroutines.delay
import kotlin.time.Duration

/**
 * Marks what the module has not settled yet: using it without opting in is a compilation error.
 * //shared opts in with its `opts`, for every platform at once, rather than with `@OptIn` at each
 * use, so it compiles only where the compiler of the platform gets the option.
 */
@RequiresOptIn(level = RequiresOptIn.Level.ERROR)
@Retention(AnnotationRetention.BINARY)
annotation class ExperimentalGreetingApi

/** Common code, compiled for every platform with its own platformName(). */
fun greeting(): String = greetingFrom(platformName())

/** Internal to the module: only the tests of //shared, its friends, call it (see //tests:shared_test). */
internal fun greetingFrom(platform: String): String = "${salutation()} from $platform"

/** The word a greeting starts with. */
@ExperimentalGreetingApi
private fun salutation(): String = "Hello"

/**
 * The greeting, after waiting for [duration]: common code calling kotlinx.coroutines, of which each
 * platform compiles against its own variant, from @kmp_maven.
 */
suspend fun greetingAfter(duration: Duration): String {
  delay(duration)
  return greeting()
}
