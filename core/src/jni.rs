//! The Android interface. Mirrors `ffi.rs`, for `Lexicon.kt`.

use jni::{
    EnvUnowned,
    errors::{Error, LogErrorAndDefault},
    objects::{JByteArray, JClass},
    sys::{jboolean, jint, jlong},
};

use crate::{Pack, ffi};

/// Runs a lookup and hands its text back as bytes, or null for no result.
fn reply<'a>(
    mut env: EnvUnowned<'a>,
    pack: jlong,
    input: Option<JByteArray<'a>>,
    f: impl FnOnce(&Pack, &str) -> Option<String>,
) -> JByteArray<'a> {
    env.with_env(|env| -> Result<_, Error> {
        let input = input
            .map(|a| env.convert_byte_array(a))
            .transpose()?
            .unwrap_or_default();
        // SAFETY: Kotlin only passes the pointer that `open` returned, which
        // is never freed.
        let pack = unsafe { &*(pack as *const Pack) };
        match f(pack, std::str::from_utf8(&input).unwrap_or_default()) {
            Some(text) => env.byte_array_from_slice(text.as_bytes()),
            None => Ok(JByteArray::null()),
        }
    })
    .resolve::<LogErrorAndDefault>()
}

#[unsafe(no_mangle)]
extern "system" fn Java_com_amanthanvi_dictio_Lexicon_open(
    _env: EnvUnowned,
    _class: JClass,
    fd: jint,
    offset: jlong,
    len: jlong,
) -> jlong {
    ffi::open(fd, offset as u64, len as usize).map_or(0, |pack| Box::into_raw(pack) as jlong)
}

#[unsafe(no_mangle)]
extern "system" fn Java_com_amanthanvi_dictio_Lexicon_meta<'a>(
    env: EnvUnowned<'a>,
    _class: JClass<'a>,
    pack: jlong,
) -> JByteArray<'a> {
    reply(env, pack, None, |p, _| Some(p.meta().to_owned()))
}

#[unsafe(no_mangle)]
extern "system" fn Java_com_amanthanvi_dictio_Lexicon_suggest<'a>(
    env: EnvUnowned<'a>,
    _class: JClass<'a>,
    pack: jlong,
    query: JByteArray<'a>,
    limit: jint,
) -> JByteArray<'a> {
    reply(env, pack, Some(query), |p, q| {
        serde_json::to_string(&p.suggest(q, limit.max(0) as usize)).ok()
    })
}

#[unsafe(no_mangle)]
extern "system" fn Java_com_amanthanvi_dictio_Lexicon_page<'a>(
    env: EnvUnowned<'a>,
    _class: JClass<'a>,
    pack: jlong,
    word: JByteArray<'a>,
    stay: jboolean,
) -> JByteArray<'a> {
    reply(env, pack, Some(word), |p, w| p.page(w, stay))
}

#[unsafe(no_mangle)]
extern "system" fn Java_com_amanthanvi_dictio_Lexicon_resolve<'a>(
    env: EnvUnowned<'a>,
    _class: JClass<'a>,
    pack: jlong,
    text: JByteArray<'a>,
    maybe_start: jboolean,
) -> JByteArray<'a> {
    reply(env, pack, Some(text), |p, t| p.resolve(t, maybe_start))
}

#[unsafe(no_mangle)]
extern "system" fn Java_com_amanthanvi_dictio_Lexicon_rows<'a>(
    env: EnvUnowned<'a>,
    _class: JClass<'a>,
    pack: jlong,
    words: JByteArray<'a>,
) -> JByteArray<'a> {
    reply(env, pack, Some(words), |p, w| {
        serde_json::to_string(&p.rows(w.lines())).ok()
    })
}
