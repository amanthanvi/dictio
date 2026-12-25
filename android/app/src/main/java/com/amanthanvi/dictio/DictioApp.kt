package com.amanthanvi.dictio

import android.app.Application
import android.content.Context

class DictioApp : Application() {
    val lexicon by lazy { Lexicon(this) }
    val library by lazy { Library(filesDir) }
}

val Context.lexicon get() = (applicationContext as DictioApp).lexicon
val Context.library get() = (applicationContext as DictioApp).library
