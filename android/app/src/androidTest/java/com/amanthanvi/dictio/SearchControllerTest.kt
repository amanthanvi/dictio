package com.amanthanvi.dictio

import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class SearchControllerTest {
    /** A native call already in progress can return even after its job was cancelled. */
    private class Session(
        scope: CoroutineScope, slots: Int = 2, cancellable: Boolean = false, maxPatterns: Int = slots,
    ) {
        private val replies = mutableListOf<CompletableDeferred<Suggestions>>()
        val started = mutableListOf<String>()
        val opened = mutableListOf<String>()
        val emitted = mutableListOf<SearchResult?>()
        val search = SearchController(
            scope = scope,
            suggest = { term ->
                val reply = CompletableDeferred<Suggestions>()
                started += term
                replies += reply
                if (cancellable) reply.await() else withContext(NonCancellable) { reply.await() }
            },
            onOpen = { opened += it },
            onResult = { emitted += it },
            maxInFlight = slots,
            maxPatterns = maxPatterns,
        )

        fun type(vararg edits: String) = edits.forEach(search::onQueryChanged)

        fun dispose() {
            search.dispose()
            replies.forEach { it.complete(Suggestions(emptyList())) }
        }

        fun finish(index: Int, vararg words: String) {
            replies[index].complete(Suggestions(words.map { Hit(it) }))
        }

        fun checkAnswer(term: String, vararg words: String) {
            val expected = SearchResult(term, Suggestions(words.map { Hit(it) }))
            assertEquals(expected, search.result)
            assertEquals(expected, emitted.last())
        }
    }

    private fun session(slots: Int = 2, test: Session.() -> Unit) =
        runTest(UnconfinedTestDispatcher()) {
            val session = Session(this, slots)
            try {
                session.test()
            } finally {
                // Release even non-cancellable native-call stand-ins on assertion failure.
                session.dispose()
            }
        }

    @Test fun finishingBeforeTheFieldObserverCannotOpenTheOldAnswer() = runTest(UnconfinedTestDispatcher()) {
        val search = Search("*ology")
        val reply = CompletableDeferred<Suggestions>()
        val opened = mutableListOf<String>()
        val emitted = mutableListOf<String?>()
        val controller = SearchController(
            this,
            suggest = { withContext(NonCancellable) { reply.await() } },
            onOpen = { opened += it },
            onResult = { emitted += it?.term },
            syncInput = search::syncEdit,
        )
        val disconnect = search.connect(controller)
        try {
            controller.submit()
            // Undo can change the field without calling the input transformation.
            search.editor.edit { replace(0, length, "") }
            reply.complete(Suggestions(listOf(Hit("biology"))))
            assertTrue(opened.isEmpty())
            assertEquals(listOf<String?>(null), emitted)
            assertNull(controller.result)
        } finally {
            disconnect()
            reply.complete(Suggestions())
        }
    }

    @Test fun freeingASlotChecksTheLiveFieldBeforeServingAQueuedCacheHit() = runTest(UnconfinedTestDispatcher()) {
        val search = Search("*ology")
        val reply = CompletableDeferred<Suggestions>()
        val started = mutableListOf<String>()
        val emitted = mutableListOf<String?>()
        val opened = mutableListOf<String>()
        val cache = mutableMapOf<String, Suggestions>()
        val controller = SearchController(
            this,
            suggest = { term ->
                started += term
                if (term == "*ology") withContext(NonCancellable) { reply.await() }
                else Suggestions(listOf(Hit(term)))
            },
            onOpen = { opened += it },
            onResult = { emitted += it?.term },
            maxInFlight = 1,
            cached = cache::get,
            syncInput = search::syncEdit,
        )
        val disconnect = search.connect(controller)
        try {
            search.query = "bank"
            controller.submit()
            cache["bank"] = Suggestions(listOf(Hit("bank")))
            search.editor.edit { replace(0, length, "run") }
            reply.complete(Suggestions(listOf(Hit("biology"))))
            assertEquals(listOf("*ology", "run"), started)
            assertEquals(listOf("run"), emitted)
            assertTrue(opened.isEmpty())
            controller.submit()
            assertEquals(listOf("run"), opened)
        } finally {
            disconnect()
            reply.complete(Suggestions())
        }
    }

    @Test fun prefixesCanStartWhileAnObsoletePatternIsStillRunning() = runTest(UnconfinedTestDispatcher()) {
        val session = Session(this, maxPatterns = 1)
        try {
            with(session) {
                type("*a", "*ab", "*abc")
                assertEquals(listOf("*a"), started)
                search.submit("cat")
                assertEquals(listOf("*a", "cat"), started)
                finish(1, "cat", "catch")
                finish(0, "stale")
                checkAnswer("cat", "cat", "catch")
                assertEquals(listOf("cat"), opened)
            }
        } finally {
            session.dispose()
        }
    }

    @Test fun returningToTheSameTermKeepsTheAnswerAndCanSubmitImmediately() = runTest {
        val answer = SearchResult("ser", Suggestions(listOf(Hit("serene"))))
        val opened = mutableListOf<String>()
        val controller = SearchController(
            this, suggest = { error("No lookup is needed on Back") }, onOpen = { opened.add(it) },
            initialResult = answer,
        )
        controller.onQueryChanged("ser ")
        controller.submit()
        assertEquals(listOf("serene"), opened)
        controller.onQueryChanged("")
        assertNull(controller.result)
    }

    @Test fun typingStartsImmediately() = session {
        type("s")
        assertEquals(listOf("s"), started)
        finish(0, "set", "see")
        checkAnswer("s", "set", "see")
        type("se")
        assertEquals(listOf("s", "se"), started)
        finish(1, "serene")
        checkAnswer("se", "serene")
        assertEquals(2, emitted.size)
    }

    @Test fun clearingTheSidebarCancelsReturnBeforeTheNextFrame() = runTest(UnconfinedTestDispatcher()) {
        val search = Search()
        val opened = mutableListOf<String>()
        val pending = CompletableDeferred<Suggestions>()
        val controller = SearchController(
            this,
            suggest = { withContext(NonCancellable) { pending.await() } },
            onOpen = { opened += it },
            onResult = { search.result = it },
        )
        val disconnect = search.connect(controller)
        try {
            search.query = "*ology"
            controller.submit(search.query)
            // Control-F with a selected passage keeps the sidebar mounted.
            search.query = ""
            search.result = null
            pending.complete(Suggestions(listOf(Hit("biology"))))
            assertTrue(opened.isEmpty())
            assertNull(search.result)
            assertNull(controller.result)
        } finally {
            disconnect()
            pending.complete(Suggestions())
        }
    }

    @Test fun followingAPreviewLinkKeepsTheAnswerWithoutOpeningIt() = session {
        val sidebar = Search("*ology")
        val preview = mutableStateOf<String?>("serene")
        val trail = mutableStateListOf<Route>()
        val navigation = ReaderNavigation(sidebar, trail, preview, mutableStateOf(true))
        val disconnect = sidebar.connect(search)
        try {
            search.submit()
            navigation.drillIn("calm", false)
            finish(0, "biology")
            checkAnswer("*ology", "biology")
            assertTrue(opened.isEmpty())
            assertEquals(
                listOf(Place(0, Route("serene"), passive = true), Place(1, Route("calm"))),
                destinations(true, trail, false, preview.value),
            )
            repeat(2) { search.submit() }
            assertEquals(listOf("biology"), opened)
            assertEquals(listOf("*ology"), started)
        } finally {
            disconnect()
        }
    }

    @Test fun linksAndBackCancelOnlyEarlierReturnsWhileDrilledIn() = session {
        val sidebar = Search("*ology")
        val trail = mutableStateListOf(Route("bank"), Route("river"))
        val navigation = ReaderNavigation(sidebar, trail, mutableStateOf(null), mutableStateOf(true))
        val disconnect = sidebar.connect(search)
        try {
            search.submit()
            navigation.drillIn("water", false)
            finish(0, "biology")
            checkAnswer("*ology", "biology")
            assertTrue(opened.isEmpty())
            assertEquals(Route("water"), trail.last())

            sidebar.query = "*ism"
            search.submit()
            navigation.back()
            finish(1, "realism")
            checkAnswer("*ism", "realism")
            assertTrue(opened.isEmpty())
            assertEquals(Route("river"), trail.last())

            // Back to an explicit selection, then Return before the next frame.
            sidebar.query = "*ness"
            navigation.back()
            assertEquals(Route("bank"), trail.single())
            repeat(2) { search.submit() }
            finish(2, "kindness")
            checkAnswer("*ness", "kindness")
            search.submit()
            assertEquals(listOf("kindness"), opened)
        } finally {
            disconnect()
        }
    }

    @Test fun pendingSubmitReusesTheLookupAndOpensOnce() = session {
        type("*ology")
        repeat(2) { search.submit() }
        assertTrue(opened.isEmpty())
        finish(0, "biology", "geology")
        checkAnswer("*ology", "biology", "geology")
        search.submit()
        assertEquals(listOf("biology"), opened)
        assertEquals(listOf("*ology"), started)
    }

    @Test fun onlyChangingTheSelectionRearmsSubmit() = session {
        type("run")
        finish(0, "run", "runner")
        search.submit()
        search.onSelectionChanged("run")
        search.submit()
        assertEquals(listOf("run"), opened)
        search.onSelectionChanged("runner")
        search.submit()
        assertEquals(listOf("run", "run"), opened)
        assertEquals(listOf("run"), started)
    }

    @Test fun slowQueryCannotOverwriteNewResults() = session {
        search.submit("*ology")
        type("cat")
        finish(1, "cat", "catalog")
        checkAnswer("cat", "cat", "catalog")
        finish(0, "biology")
        checkAnswer("cat", "cat", "catalog")
        assertTrue(opened.isEmpty())
    }

    @Test fun previousResultsKeepTheirQueryButCannotOpenOnSubmit() = session {
        type("run")
        finish(0, "run", "runner")
        search.submit("*ology")
        checkAnswer("run", "run", "runner")
        assertTrue(opened.isEmpty())
        finish(1, "biology")
        checkAnswer("*ology", "biology")
        assertEquals(listOf("biology"), opened)
    }

    @Test fun earlyObsoleteCompletionIsIgnored() = session {
        type("cat", "*ology")
        finish(0, "cat")
        assertNull(search.result)
        finish(1, "biology")
        checkAnswer("*ology", "biology")
    }

    @Test fun onlyTheNewestPendingQueryRunsWhenASlotOpens() = session {
        type("*a", "*ab", "*abc", "*abcd", "*abcde", "*ology")
        search.submit()
        assertEquals(listOf("*a", "*ab"), started)
        finish(0, "alpha")
        assertEquals(listOf("*a", "*ab", "*ology"), started)
        finish(1, "abacus")
        assertNull(search.result)
        assertTrue(opened.isEmpty())
        finish(2, "biology")
        checkAnswer("*ology", "biology")
        assertEquals(listOf("biology"), opened)
    }

    @Test fun aSingleSlotAlsoSkipsIntermediateEdits() = session(slots = 1) {
        type("*a", "*ab", "*abc", "*ology")
        assertEquals(listOf("*a"), started)
        finish(0, "alpha")
        assertEquals(listOf("*a", "*ology"), started)
        finish(1, "biology")
        checkAnswer("*ology", "biology")
    }

    @Test fun clearingDropsVisibleAndPendingResults() = session(slots = 1) {
        search.submit("   ")
        type("run")
        finish(0, "run")
        type("*ology", "*olog")
        search.submit()
        type("   ")
        assertNull(search.result)
        finish(1, "biology")
        search.submit()
        assertEquals(listOf("run", "*ology"), started)
        assertNull(emitted.last())
        assertTrue(opened.isEmpty())
    }

    @Test fun returningToAnUnsettledTermRejectsItsOldRequest() = session {
        search.submit("*ology")
        type("*olog", "*ology")
        assertEquals(listOf("*ology", "*olog"), started)
        finish(0, "stale")
        finish(1, "apologize")
        assertNull(search.result)
        finish(2, "biology")
        checkAnswer("*ology", "biology")
        assertTrue(opened.isEmpty())
    }

    @Test fun retypingAfterClearStartsFresh() = session {
        search.submit("*ology")
        type("", "*ology")
        assertEquals(listOf("*ology", "*ology"), started)
        finish(0, "stale")
        assertNull(search.result)
        finish(1, "biology")
        checkAnswer("*ology", "biology")
        assertTrue(opened.isEmpty())
    }

    @Test fun returningToTheVisibleAnswerReusesIt() = session {
        type("bank")
        finish(0, "bank", "banking")
        search.submit("bankz")
        type("bank")
        finish(1, "banker")
        checkAnswer("bank", "bank", "banking")
        assertTrue(opened.isEmpty())
        search.submit()
        assertEquals(listOf("bank"), opened)
        assertEquals(listOf("bank", "bankz"), started)
    }

    @Test fun trailingSpaceCancelsSubmitWithoutRepeatingLookup() = session {
        search.submit("take")
        type("take ")
        finish(0, "take", "take off")
        checkAnswer("take", "take", "take off")
        assertTrue(opened.isEmpty())
        search.submit()
        assertEquals(listOf("take"), opened)
        assertEquals(listOf("take"), started)
    }

    @Test fun unchangedQueryKeepsPendingSubmit() = session {
        search.submit("*ology")
        type("*ology")
        finish(0, "biology")
        assertEquals(listOf("biology"), opened)
        assertEquals(listOf("*ology"), started)
    }

    @Test fun choosingAnotherResultCancelsLateSubmit() = session {
        type("bank")
        finish(0, "bank", "banking")
        search.submit("*ology")
        search.onSelectionChanged("banking")
        finish(1, "biology")
        checkAnswer("*ology", "biology")
        assertTrue(opened.isEmpty())
    }

    @Test fun leavingSearchCancelsPendingSubmit() = session {
        search.submit("*ology")
        search.onSelectionChanged(null)
        finish(0, "biology")
        checkAnswer("*ology", "biology")
        search.submit("*ism")
        search.cancelPendingSubmit()
        finish(1, "realism")
        checkAnswer("*ism", "realism")
        assertTrue(opened.isEmpty())
    }

    @Test fun disposalPreventsLateResultsAndQueuedWork() = session(slots = 1) {
        search.submit("*ology")
        search.submit("*ism")
        search.dispose()
        finish(0, "biology")
        search.submit("cat")
        assertEquals(listOf("*ology"), started)
        assertNull(search.result)
        assertTrue(emitted.isEmpty() && opened.isEmpty())
    }

    @Test fun emptyResultsDoNotOpenOrStayArmed() = session {
        search.submit("zzzzqqqq")
        finish(0)
        checkAnswer("zzzzqqqq")
        search.submit()
        type("cat")
        finish(1, "cat")
        assertTrue(opened.isEmpty())
    }

    @Test fun capitalizationChangesTheOrder() = session {
        type("polish")
        finish(0, "polish", "Polish")
        type("Polish")
        assertEquals(listOf("polish", "Polish"), started)
        finish(1, "Polish", "polish")
        checkAnswer("Polish", "Polish", "polish")
    }

    @Test fun submitMayArriveBeforeTheEdit() = session {
        search.submit("bank")
        assertTrue(opened.isEmpty())
        finish(0, "bank", "banking")
        assertEquals(listOf("bank"), opened)
        assertEquals(listOf("bank"), started)
    }

    @Test fun cancellableLookupReleasesItsSlot() = runTest {
        val session = Session(this, slots = 1, cancellable = true)
        session.type("first", "second")
        runCurrent()
        assertEquals(listOf("first", "second"), session.started)
        session.finish(1, "second")
        runCurrent()
        session.checkAnswer("second", "second")
    }

    @Test fun cancellingTheScopeAlsoStopsDelivery() = runTest(UnconfinedTestDispatcher()) {
        val scope = CoroutineScope(coroutineContext + SupervisorJob())
        val session = Session(scope)
        session.search.submit("*ology")
        scope.cancel()
        session.finish(0, "biology")
        session.search.submit("cat")
        assertEquals(listOf("*ology"), session.started)
        assertTrue(session.emitted.isEmpty() && session.opened.isEmpty())
    }

    @Test fun tappingTheCurrentSelectionCancelsANewerSubmit() = session {
        search.submit("bank")
        finish(0, "bank", "banking")
        search.submit("*ology")
        search.onSelectionChanged("bank")
        finish(1, "biology")
        checkAnswer("*ology", "biology")
        assertEquals(listOf("bank"), opened)
    }

    @Test fun blockingCallsAreBoundedAndDeliveryReturnsToTheCaller() = runBlocking {
        val caller = Thread.currentThread()
        val started = Channel<String>(Channel.UNLIMITED)
        val release = CountDownLatch(1)
        val opened = CompletableDeferred<String>()
        val search = SearchController(
            scope = this,
            suggest = { term ->
                withContext(Dispatchers.Default) {
                    assertTrue(Thread.currentThread() !== caller)
                    started.send(term)
                    // Block the worker, just as a native call would.
                    assertTrue(release.await(5, TimeUnit.SECONDS))
                    Suggestions(listOf(Hit(term)))
                }
            },
            onOpen = {
                assertEquals(caller, Thread.currentThread())
                opened.complete(it)
            },
            onResult = { assertEquals(caller, Thread.currentThread()) },
        )
        withTimeout(5_000) {
            try {
                for (term in listOf("*a", "*ab")) {
                    search.onQueryChanged(term)
                    assertEquals(term, started.receive())
                }
                search.onQueryChanged("*abc")
                search.onQueryChanged("*abcd")
                search.submit("*ology")
                assertTrue(started.tryReceive().isFailure)
            } finally {
                release.countDown()
            }
            assertEquals("*ology", started.receive())
            assertEquals("*ology", opened.await())
            assertTrue(started.tryReceive().isFailure)
        }
    }
}
