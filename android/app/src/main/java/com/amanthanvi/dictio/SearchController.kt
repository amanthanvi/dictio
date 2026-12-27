package com.amanthanvi.dictio

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

data class SearchResult(val term: String, val suggestions: Suggestions)

/**
 * Called on the UI thread. A blocking native query can finish after cancellation,
 * so only the current request may replace the answer or act on an IME submit.
 * A second slot lets ordinary typing overtake a slow wildcard search.
 */
internal class SearchController(
    private val scope: CoroutineScope,
    private val suggest: suspend (String) -> Suggestions,
    private val onOpen: (String) -> Unit,
    private val onResult: (SearchResult?) -> Unit = {},
    private val maxInFlight: Int = 2,
    initialResult: SearchResult? = null,
    private val cached: (String) -> Suggestions? = { null },
) {
    private class Request(val term: String) {
        var job: Job? = null
    }

    var result: SearchResult? = initialResult
        private set

    private var query = initialResult?.term.orEmpty()
    private var pendingSubmit = false
    private var opened: String? = null
    private var request: Request? = null
    private var running = 0
    private var disposed = false

    fun onQueryChanged(value: String) {
        if (disposed || !scope.isActive || value == query) return
        pendingSubmit = false
        val term = value.trim()
        val previous = query.trim()
        query = value
        if (term == previous) return

        opened = null
        cancelRequest()
        if (term.isEmpty()) {
            result = null
            onResult(null)
        } else if (result?.term != term) {
            val hit = cached(term)
            if (hit != null) {
                result = SearchResult(term, hit)
                onResult(result)
            } else {
                request = Request(term)
                startIfPossible()
            }
        }
    }

    fun submit(value: String = query) {
        if (disposed || !scope.isActive) return
        onQueryChanged(value)
        if (opened != null) return
        if (request != null) {
            pendingSubmit = true
            return
        }
        val word = result?.suggestions?.hits?.firstOrNull()?.word ?: return
        opened = word
        onOpen(word)
    }

    fun cancelPendingSubmit() { pendingSubmit = false }

    fun onSelectionChanged(selected: String?) {
        pendingSubmit = false
        if (selected != opened) opened = null
    }

    fun dispose() {
        disposed = true
        pendingSubmit = false
        cancelRequest()
    }

    private fun cancelRequest() {
        val old = request
        request = null
        old?.job?.cancel()
    }

    // Only one request can be waiting. If typing outruns both slots, the next
    // free one picks up the newest term, skipping all intermediate edits.
    private fun startIfPossible() {
        val next = request ?: return
        if (next.job != null || running >= maxInFlight || !scope.isActive) return
        running++
        next.job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                val answer = suggest(next.term)
                if (isActive && next === request) {
                    request = null
                    result = SearchResult(next.term, answer)
                    onResult(result)
                    if (pendingSubmit) {
                        pendingSubmit = false
                        submit()
                    }
                }
            } finally {
                running--
                if (request !== next) startIfPossible()
            }
        }
    }
}
