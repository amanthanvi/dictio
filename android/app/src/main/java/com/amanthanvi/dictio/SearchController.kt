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
 * Bounded concurrency keeps ordinary prefix typing responsive even while an
 * earlier wildcard scan is still finishing in native code.
 */
internal class SearchController(
    private val scope: CoroutineScope,
    private val suggest: suspend (String) -> Suggestions,
    private val onOpen: (String) -> Unit,
    private val onResult: (SearchResult?) -> Unit = {},
    private val maxInFlight: Int = 2,
    private val maxPatterns: Int = maxInFlight,
    initialResult: SearchResult? = null,
    private val cached: (String) -> Suggestions? = { null },
    private val syncInput: () -> Unit = {},
) {
    private class Request(val term: String, val pattern: Boolean) {
        var started = false
        var job: Job? = null
    }

    var result: SearchResult? = initialResult
        private set

    private var query = initialResult?.term.orEmpty()
    private var pendingSubmit = false
    private var opened: String? = null
    private var request: Request? = null
    private var running = 0
    private var runningPatterns = 0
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
                request = Request(term, isPattern(term))
                startIfPossible(checkCache = false)
            }
        }
    }

    fun submit(value: String = query) {
        if (disposed || !scope.isActive) return
        onQueryChanged(value)
        if (opened != null) return
        val term = query.trim()
        if (term.isEmpty()) return
        if (request != null) {
            pendingSubmit = true
            return
        }
        val current = result
        if (current == null || current.term != term) {
            val hit = cached(term)
            if (hit != null) {
                val resolved = SearchResult(term, hit)
                result = resolved
                onResult(resolved)
            } else {
                request = Request(term, isPattern(term))
                pendingSubmit = true
                startIfPossible(checkCache = false)
                return
            }
        }
        val word = result?.takeIf { it.term == term }?.suggestions?.hits?.firstOrNull()?.word ?: return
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

    private fun canStart(next: Request): Boolean {
        // Even a cancelled native scan occupies a slot until it returns.
        // Leave room for normal typing when the user clears a slow pattern.
        if (running >= maxInFlight) return false
        return !next.pattern || runningPatterns < maxPatterns
    }

    // Only one request can be waiting. If typing outruns available slots, the next
    // free slot picks up the newest term, skipping all intermediate edits.
    private fun startIfPossible(checkCache: Boolean = true) {
        val next = request ?: return
        if (next.started || !scope.isActive) return
        if (checkCache) {
            val hit = cached(next.term)
            if (hit != null) {
                request = null
                result = SearchResult(next.term, hit)
                onResult(result)
                if (pendingSubmit) {
                    pendingSubmit = false
                    submit()
                }
                return
            }
        }
        if (!canStart(next)) return
        next.started = true
        running++
        if (next.pattern) runningPatterns++
        next.job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                val answer = try {
                    suggest(next.term)
                } finally {
                    running--
                    if (next.pattern) runningPatterns--
                    // An edit may have committed before the field observer ran.
                    // Recheck even on cancellation before starting queued work.
                    if (!disposed && scope.isActive) syncInput()
                }
                if (!disposed && isActive && next === request) {
                    request = null
                    result = SearchResult(next.term, answer)
                    onResult(result)
                    if (pendingSubmit) {
                        pendingSubmit = false
                        submit()
                    }
                }
            } finally {
                if (request === next) {
                    request = null
                    pendingSubmit = false
                }
                if (!disposed && request != null && request !== next) startIfPossible(checkCache = true)
            }
        }
    }

    private companion object {
        fun isPattern(term: String): Boolean = '*' in term || '?' in term
    }
}
