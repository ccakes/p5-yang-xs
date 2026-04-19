/*
 * XS.xs — YANG::XS bindings for libyang3
 *
 * Layout: a single XS file with multiple PACKAGE= sections for each class.
 *
 * Memory model
 * ------------
 * Each Perl wrapper is a scalar reference whose SvIV holds the raw C pointer,
 * blessed into the appropriate class:
 *
 *   YANG::XS::Context   -> struct ly_ctx *
 *   YANG::XS::Module    -> struct lys_module * (borrowed; owned by the ctx)
 *   YANG::XS::Data      -> struct lyd_node *
 *
 * Contexts and root data trees own their libyang memory and free it in
 * DESTROY. Module handles and non-root data-node views are aliases onto
 * memory owned elsewhere and are never freed.
 *
 * For Data nodes the hash keys carry the state instead of magic:
 *   _ptr        -> IV holding the lyd_node* (root or internal node);
 *                  set to undef once invalidated by remove()
 *   _owned      -> 1 on the root wrapper, 0 on views
 *   _ctx        -> refcount-bumping ref to YANG::XS::Context, so the ctx
 *                  cannot be freed while any data wrapper refers to it
 *   _root       -> (views only) refcount-bumping ref to the owning root
 *                  wrapper. Lets Perl's ordinary refcount GC guarantee
 *                  that the root's lyd_free_all in DESTROY fires only
 *                  after the last view of the tree also drops. Roots
 *                  have no _root.
 *   _views      -> (roots only, lazy) arrayref of weak refs to every
 *                  live view of this tree. Used by remove() to clear
 *                  _ptr on aliases pointing into the freed subtree.
 *   _in_session -> (subtree-iter roots only) refcount-bumping ref to a
 *                  YANG::XS::Data::_InputSession holding the libyang
 *                  ly_in handle so next_sibling can lazily parse the
 *                  next sibling subtree from the same input source.
 */

#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#include <libyang/libyang.h>
#include <libyang/version.h>
#include <string.h>
#include <stdlib.h>

/* ------------------------------------------------------------------ */
/* Glue: YANG::XS::Data wrapper state                                   */
/* ------------------------------------------------------------------ */

/*
 * We bless a blessed hashref (HV) for Data nodes so we can attach extra
 * metadata: pointer, owned flag, and a keep-alive context reference.
 *
 * The hash keys are:
 *   _ptr   -> IV(pointer)
 *   _owned -> IV(1) if we must free the tree in DESTROY
 *   _ctx   -> SV ref to YANG::XS::Context (keeps the C ctx alive)
 */
#define DATA_KEY_PTR        "_ptr"
#define DATA_KEY_OWNED      "_owned"
#define DATA_KEY_CTX        "_ctx"
#define DATA_KEY_ROOT       "_root"
#define DATA_KEY_VIEWS      "_views"
#define DATA_KEY_IN_SESSION "_in_session"

/* Per-root input handle kept alive across lazy subtree-mode parses.
 * Owned by the YANG::XS::Data root wrapper that holds the cursor and
 * freed in YANG::XS::Data::_InputSession::DESTROY. */
typedef struct YangXSInputSession {
    struct ly_in *in;
    char *buf;            /* heap copy of the input string (memory mode); NULL for filepath */
    LYD_FORMAT format;
    uint32_t parse_opts;
    uint32_t validate_opts;
    int destroy_in;       /* second arg to ly_in_free */
    int more_pending;     /* 1 if previous parse returned LY_ENOT */
} YangXSInputSession;

static struct lyd_node *
data_ptr(pTHX_ SV *sv) {
    HV *hv;
    SV **p;
    if (!SvROK(sv) || SvTYPE(SvRV(sv)) != SVt_PVHV) {
        croak("YANG::XS::Data: not a hashref");
    }
    hv = (HV*)SvRV(sv);
    p = hv_fetchs(hv, DATA_KEY_PTR, 0);
    if (!p || !SvOK(*p)) return NULL;
    return INT2PTR(struct lyd_node*, SvIV(*p));
}

/* Same as data_ptr but throws "node has been removed" instead of returning
 * NULL. Use from any method that reads or mutates node state — anything
 * that would otherwise misbehave on a wrapper whose node was freed by
 * remove(). Construction-time callers (parse, DESTROY) keep using
 * data_ptr() directly. */
static struct lyd_node *
data_ptr_or_die(pTHX_ SV *sv) {
    struct lyd_node *node = data_ptr(aTHX_ sv);
    if (!node) croak("YANG::XS::Data: node has been removed");
    return node;
}

static struct ly_ctx *
data_ctx(pTHX_ SV *sv) {
    HV *hv;
    SV **p;
    if (!SvROK(sv) || SvTYPE(SvRV(sv)) != SVt_PVHV) return NULL;
    hv = (HV*)SvRV(sv);
    p = hv_fetchs(hv, DATA_KEY_CTX, 0);
    if (!p || !SvROK(*p) || !SvOBJECT(SvRV(*p))) return NULL;
    return INT2PTR(struct ly_ctx*, SvIV(SvRV(*p)));
}

static SV *
data_ctx_sv(pTHX_ SV *sv) {
    HV *hv;
    SV **p;
    if (!SvROK(sv) || SvTYPE(SvRV(sv)) != SVt_PVHV) return &PL_sv_undef;
    hv = (HV*)SvRV(sv);
    p = hv_fetchs(hv, DATA_KEY_CTX, 0);
    if (!p || !SvOK(*p)) return &PL_sv_undef;
    return *p;
}

/* Given any Data SV (root or view), return the SV that corresponds to
 * the *owning root* wrapper: self's _root if self is a view, otherwise
 * self. Used when spawning a new view so every view points directly at
 * the root (no chains) and its refcount keeps the root alive. */
static SV *
data_root_sv(pTHX_ SV *sv) {
    HV *hv;
    SV **p;
    if (!SvROK(sv) || SvTYPE(SvRV(sv)) != SVt_PVHV) return sv;
    hv = (HV*)SvRV(sv);
    p = hv_fetchs(hv, DATA_KEY_ROOT, 0);
    if (p && SvROK(*p)) return *p;
    return sv;
}

/* Get-or-create the _views array on a root wrapper. Returns NULL if the
 * given SV is not a hashref (shouldn't happen for legitimate root SVs).
 * The array stores weak refs to view HVs; remove() walks it to invalidate
 * aliases pointing into a freed subtree. Compaction of stale slots
 * happens lazily in remove(). */
static AV *
data_views_av(pTHX_ SV *root_sv) {
    HV *root_hv;
    SV **vp;
    AV *views;
    if (!SvROK(root_sv) || SvTYPE(SvRV(root_sv)) != SVt_PVHV) return NULL;
    root_hv = (HV*)SvRV(root_sv);
    vp = hv_fetchs(root_hv, DATA_KEY_VIEWS, 0);
    if (vp && SvROK(*vp) && SvTYPE(SvRV(*vp)) == SVt_PVAV) {
        return (AV*)SvRV(*vp);
    }
    views = newAV();
    (void)hv_stores(root_hv, DATA_KEY_VIEWS, newRV_noinc((SV*)views));
    return views;
}

/* Build a Data wrapper. Takes ownership of `node` iff owned != 0.
 * For views (owned == 0), pass the owning root SV in root_sv so the
 * view holds a refcount on it; pass NULL for a freshly-owned root.
 * Views are weakly registered on the root's _views array so remove()
 * can invalidate every alias that points into a freed subtree. */
static SV *
data_wrap(pTHX_ const char *class, struct lyd_node *node, int owned,
          SV *ctx_sv, SV *root_sv) {
    HV *hv = newHV();
    SV *rv;
    (void)hv_stores(hv, DATA_KEY_PTR,   newSViv(PTR2IV(node)));
    (void)hv_stores(hv, DATA_KEY_OWNED, newSViv(owned ? 1 : 0));
    if (ctx_sv && SvOK(ctx_sv)) {
        (void)hv_stores(hv, DATA_KEY_CTX, SvREFCNT_inc(ctx_sv));
    }
    if (!owned && root_sv && SvROK(root_sv)) {
        (void)hv_stores(hv, DATA_KEY_ROOT, SvREFCNT_inc(root_sv));
    }
    rv = newRV_noinc((SV*)hv);
    sv_bless(rv, gv_stashpv(class, GV_ADD));

    /* Weak-register every view in the owning root's view registry so
     * remove() can null out aliases without keeping them alive. */
    if (!owned && root_sv && SvROK(root_sv)) {
        AV *views = data_views_av(aTHX_ root_sv);
        if (views) {
            SV *weak = newRV_inc((SV*)hv);
            sv_rvweaken(weak);
            av_push(views, weak);
        }
    }
    return rv;
}

/* Wrap a YangXSInputSession C struct as a blessed scalar so it gets
 * freed via Perl's refcount GC. */
static SV *
input_session_wrap(pTHX_ struct ly_in *in, char *buf, LYD_FORMAT format,
                   uint32_t parse_opts, uint32_t validate_opts,
                   int destroy_in, int more_pending) {
    YangXSInputSession *sess;
    SV *rv;
    Newxz(sess, 1, YangXSInputSession);
    sess->in            = in;
    sess->buf           = buf;
    sess->format        = format;
    sess->parse_opts    = parse_opts;
    sess->validate_opts = validate_opts;
    sess->destroy_in    = destroy_in;
    sess->more_pending  = more_pending;
    rv = newSV(0);
    sv_setref_pv(rv, "YANG::XS::Data::_InputSession", (void*)sess);
    return rv;
}

/* Recursively walk a subtree, recording the C address of every node into
 * an HV (key = decimal pointer string, value = PL_sv_yes). Used by
 * _remove to invalidate aliases pointing into the freed subtree. */
static void
collect_subtree_ptrs(pTHX_ HV *into, const struct lyd_node *node) {
    char keybuf[32];
    int klen;
    const struct lyd_node *kid;
    if (!node) return;
    klen = snprintf(keybuf, sizeof keybuf, "%" UVuf, (UV)PTR2IV(node));
    (void)hv_store(into, keybuf, klen, &PL_sv_yes, 0);
    if (node->schema &&
        (node->schema->nodetype &
         (LYS_CONTAINER | LYS_LIST | LYS_RPC | LYS_ACTION | LYS_NOTIF))) {
        LY_LIST_FOR(((const struct lyd_node_inner*)node)->child, kid) {
            collect_subtree_ptrs(aTHX_ into, kid);
        }
    }
}

/* Clear libyang error list on a context. Used at the start of every
 * parse / validate / check_* call so $ctx->last_errors reflects only the
 * most recent operation. */
static void
ctx_clear_errors(struct ly_ctx *ctx) {
    if (ctx) ly_err_clean(ctx, NULL);
}

/* Convert a single ly_err_item to a YANG::XS::Error object. */
static SV *
err_item_to_sv(pTHX_ const struct ly_err_item *it) {
    HV *hv = newHV();
    SV *rv;
    const char *path;

    (void)hv_stores(hv, "code",       newSViv((IV)it->err));
    (void)hv_stores(hv, "validation", newSViv((IV)it->vecode));
    (void)hv_stores(hv, "level",      newSViv((IV)it->level));

    if (it->msg)
        (void)hv_stores(hv, "message", newSVpv(it->msg, 0));
    else
        (void)hv_stores(hv, "message", newSVpv("(no message)", 0));

    path = it->data_path ? it->data_path : it->schema_path;
    if (path)   (void)hv_stores(hv, "path",   newSVpv(path, 0));
    if (it->apptag) (void)hv_stores(hv, "apptag", newSVpv(it->apptag, 0));
    if (it->line)   (void)hv_stores(hv, "line",   newSVuv((UV)it->line));

    rv = newRV_noinc((SV*)hv);
    sv_bless(rv, gv_stashpv("YANG::XS::Error", GV_ADD));
    return rv;
}

/* Throw a YANG::XS::Error built from the most recent libyang error on ctx.
 * If no error is present, synthesise one from the LY_ERR code. Never returns. */
static void
throw_ly_error(pTHX_ struct ly_ctx *ctx, LY_ERR code, const char *fallback_msg) {
    const struct ly_err_item *it = ctx ? ly_err_last(ctx) : NULL;
    SV *err;

    if (it) {
        err = err_item_to_sv(aTHX_ it);
    } else {
        HV *hv = newHV();
        SV *rv;
        (void)hv_stores(hv, "code",       newSViv((IV)code));
        (void)hv_stores(hv, "validation", newSViv(0));
        (void)hv_stores(hv, "message",    newSVpv(fallback_msg ? fallback_msg : ly_strerr(code), 0));
        rv = newRV_noinc((SV*)hv);
        sv_bless(rv, gv_stashpv("YANG::XS::Error", GV_ADD));
        err = rv;
    }
    /* Croak with a blessed reference so die() receives the error object. */
    croak_sv(sv_2mortal(err));
}

/* Coerce a lyd_node_term's value to an idiomatic Perl SV using its schema
 * type. Returns a mortal SV. */
static SV *
term_value_to_sv(pTHX_ const struct lyd_node *node) {
    const struct lysc_node_leaf *leaf;
    const struct lysc_type *type;
    const char *s;

    if (!node || !node->schema) return newSVsv(&PL_sv_undef);
    if (!(node->schema->nodetype & (LYS_LEAF | LYS_LEAFLIST)))
        return newSVsv(&PL_sv_undef);

    leaf  = (const struct lysc_node_leaf *)node->schema;
    type  = leaf->type;
    s     = lyd_get_value(node);
    if (!s) s = "";

    switch (type ? type->basetype : LY_TYPE_STRING) {
    case LY_TYPE_INT8:
    case LY_TYPE_INT16:
    case LY_TYPE_INT32: {
        return newSViv((IV)strtol(s, NULL, 10));
    }
    case LY_TYPE_UINT8:
    case LY_TYPE_UINT16:
    case LY_TYPE_UINT32: {
        return newSVuv((UV)strtoul(s, NULL, 10));
    }
    case LY_TYPE_INT64:
    case LY_TYPE_UINT64: {
        /* Bless into Math::BigInt to avoid precision loss. We let Perl
         * do it via ->new("<string>"). */
        dSP;
        int count;
        SV *result;
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        XPUSHs(sv_2mortal(newSVpv("Math::BigInt", 0)));
        XPUSHs(sv_2mortal(newSVpv(s, 0)));
        PUTBACK;
        count = call_method("new", G_SCALAR);
        SPAGAIN;
        if (count != 1) croak("Math::BigInt->new returned %d values", count);
        result = newSVsv(POPs);
        PUTBACK;
        FREETMPS;
        LEAVE;
        return result;
    }
    case LY_TYPE_DEC64: {
        dSP;
        int count;
        SV *result;
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        XPUSHs(sv_2mortal(newSVpv("Math::BigFloat", 0)));
        XPUSHs(sv_2mortal(newSVpv(s, 0)));
        PUTBACK;
        count = call_method("new", G_SCALAR);
        SPAGAIN;
        if (count != 1) croak("Math::BigFloat->new returned %d values", count);
        result = newSVsv(POPs);
        PUTBACK;
        FREETMPS;
        LEAVE;
        return result;
    }
    case LY_TYPE_BOOL: {
        dSP;
        int count;
        SV *result;
        const char *fn = (strcmp(s, "true") == 0) ? "true" : "false";
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        PUTBACK;
        count = call_pv(Perl_form(aTHX_ "JSON::PP::%s", fn), G_SCALAR);
        SPAGAIN;
        if (count != 1) croak("JSON::PP::%s returned %d values", fn, count);
        result = newSVsv(POPs);
        PUTBACK;
        FREETMPS;
        LEAVE;
        return result;
    }
    case LY_TYPE_EMPTY: {
        dSP;
        int count;
        SV *result;
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        PUTBACK;
        count = call_pv("YANG::XS::Empty::instance", G_SCALAR);
        SPAGAIN;
        if (count != 1) croak("YANG::XS::Empty::instance returned %d values", count);
        result = newSVsv(POPs);
        PUTBACK;
        FREETMPS;
        LEAVE;
        return result;
    }
    case LY_TYPE_BITS: {
        /* lyd_get_value returns the canonical space-separated form. Split. */
        AV *av = newAV();
        const char *p = s;
        while (*p) {
            const char *start = p;
            while (*p && *p != ' ') p++;
            if (p > start) av_push(av, newSVpvn(start, p - start));
            while (*p == ' ') p++;
        }
        return newRV_noinc((SV*)av);
    }
    case LY_TYPE_BINARY:
    case LY_TYPE_STRING:
    case LY_TYPE_ENUM:
    case LY_TYPE_IDENT:
    case LY_TYPE_INST:
    case LY_TYPE_LEAFREF:
    case LY_TYPE_UNION:
    default:
        return newSVpv(s, 0);
    }
}

/* Walk a data tree into a Perl structure (hashref) using RFC 7951 prefix
 * conventions. For top-level and cross-module children the key is
 * "module:name"; for same-module descendants the key is the plain name. */
static SV *tree_to_perl(pTHX_ const struct lyd_node *siblings);

static void
append_child(pTHX_ HV *out, const struct lyd_node *cur,
             const struct lys_module *parent_mod)
{
    const struct lys_module *mod;
    SV *key_sv;
    const char *key;
    STRLEN key_len;
    SV **existing;
    SV *value;

    if (!cur->schema) {
        /* Opaque node — skip for now. Could be exposed via raw_value. */
        return;
    }
    mod = cur->schema->module;

    if (!parent_mod || parent_mod != mod) {
        key_sv = sv_2mortal(newSVpvf("%s:%s", mod->name, cur->schema->name));
    } else {
        key_sv = sv_2mortal(newSVpv(cur->schema->name, 0));
    }
    key = SvPV(key_sv, key_len);

    if (cur->schema->nodetype & (LYS_CONTAINER | LYS_RPC | LYS_ACTION | LYS_NOTIF)) {
        HV *child_hv = newHV();
        const struct lyd_node *kid;
        LY_LIST_FOR(((const struct lyd_node_inner *)cur)->child, kid) {
            append_child(aTHX_ child_hv, kid, mod);
        }
        value = newRV_noinc((SV*)child_hv);
        (void)hv_store(out, key, (I32)key_len, value, 0);
    } else if (cur->schema->nodetype == LYS_LIST) {
        /* Each list entry is a hashref, entries for the same key accumulate. */
        HV *entry_hv = newHV();
        const struct lyd_node *kid;
        LY_LIST_FOR(((const struct lyd_node_inner *)cur)->child, kid) {
            append_child(aTHX_ entry_hv, kid, mod);
        }
        existing = hv_fetch(out, key, (I32)key_len, 0);
        if (existing && SvROK(*existing) && SvTYPE(SvRV(*existing)) == SVt_PVAV) {
            av_push((AV*)SvRV(*existing), newRV_noinc((SV*)entry_hv));
        } else {
            AV *av = newAV();
            av_push(av, newRV_noinc((SV*)entry_hv));
            (void)hv_store(out, key, (I32)key_len, newRV_noinc((SV*)av), 0);
        }
    } else if (cur->schema->nodetype == LYS_LEAFLIST) {
        SV *item = term_value_to_sv(aTHX_ cur);
        existing = hv_fetch(out, key, (I32)key_len, 0);
        if (existing && SvROK(*existing) && SvTYPE(SvRV(*existing)) == SVt_PVAV) {
            av_push((AV*)SvRV(*existing), item);
        } else {
            AV *av = newAV();
            av_push(av, item);
            (void)hv_store(out, key, (I32)key_len, newRV_noinc((SV*)av), 0);
        }
    } else if (cur->schema->nodetype == LYS_LEAF) {
        (void)hv_store(out, key, (I32)key_len, term_value_to_sv(aTHX_ cur), 0);
    } else if (cur->schema->nodetype & (LYS_ANYXML | LYS_ANYDATA)) {
        const char *raw = lyd_get_value(cur);
        (void)hv_store(out, key, (I32)key_len, newSVpv(raw ? raw : "", 0), 0);
    }
    /* Choice/case are transparent — libyang never creates data nodes for
     * them, so they don't appear here. */
}

static SV *
tree_to_perl(pTHX_ const struct lyd_node *siblings) {
    HV *out = newHV();
    const struct lyd_node *cur;
    LY_LIST_FOR(siblings, cur) {
        append_child(aTHX_ out, cur, NULL);
    }
    return newRV_noinc((SV*)out);
}

/* ---------- LYD_FORMAT helpers ---------- */

static LYS_INFORMAT
lys_informat_from_name(const char *name) {
    if (!name) return LYS_IN_YANG;
    if (strcmp(name, "yang") == 0) return LYS_IN_YANG;
    if (strcmp(name, "yin")  == 0) return LYS_IN_YIN;
    return LYS_IN_UNKNOWN;
}

/* ================================================================== */
MODULE = YANG::XS    PACKAGE = YANG::XS

BOOT:
    /* Ensure JSON::PP and Math::Big* are available for type coercion. */
    load_module(PERL_LOADMOD_NOIMPORT, newSVpv("JSON::PP", 0), NULL, NULL);
    load_module(PERL_LOADMOD_NOIMPORT, newSVpv("Math::BigInt", 0), NULL, NULL);
    load_module(PERL_LOADMOD_NOIMPORT, newSVpv("Math::BigFloat", 0), NULL, NULL);

const char *
libyang_version()
  CODE:
    RETVAL = LY_VERSION;
  OUTPUT:
    RETVAL

# ---------------- Constants ----------------
# A single lookup function exposes every libyang constant by name.

unsigned int
_const(name)
    const char *name
  CODE:
    /* ctx */
    if      (strcmp(name, "LY_CTX_ALL_IMPLEMENTED")       == 0) RETVAL = LY_CTX_ALL_IMPLEMENTED;
    else if (strcmp(name, "LY_CTX_REF_IMPLEMENTED")       == 0) RETVAL = LY_CTX_REF_IMPLEMENTED;
    else if (strcmp(name, "LY_CTX_NO_YANGLIBRARY")        == 0) RETVAL = LY_CTX_NO_YANGLIBRARY;
    else if (strcmp(name, "LY_CTX_DISABLE_SEARCHDIRS")    == 0) RETVAL = LY_CTX_DISABLE_SEARCHDIRS;
    else if (strcmp(name, "LY_CTX_DISABLE_SEARCHDIR_CWD") == 0) RETVAL = LY_CTX_DISABLE_SEARCHDIR_CWD;
    else if (strcmp(name, "LY_CTX_PREFER_SEARCHDIRS")     == 0) RETVAL = LY_CTX_PREFER_SEARCHDIRS;
    else if (strcmp(name, "LY_CTX_EXPLICIT_COMPILE")      == 0) RETVAL = LY_CTX_EXPLICIT_COMPILE;
    else if (strcmp(name, "LY_CTX_ENABLE_IMP_FEATURES")   == 0) RETVAL = LY_CTX_ENABLE_IMP_FEATURES;
    else if (strcmp(name, "LY_CTX_LEAFREF_EXTENDED")      == 0) RETVAL = LY_CTX_LEAFREF_EXTENDED;
    else if (strcmp(name, "LY_CTX_LEAFREF_LINKING")       == 0) RETVAL = LY_CTX_LEAFREF_LINKING;
    else if (strcmp(name, "LY_CTX_BUILTIN_PLUGINS_ONLY")  == 0) RETVAL = LY_CTX_BUILTIN_PLUGINS_ONLY;
    /* parse */
    else if (strcmp(name, "LYD_PARSE_ONLY")               == 0) RETVAL = LYD_PARSE_ONLY;
    else if (strcmp(name, "LYD_PARSE_STRICT")             == 0) RETVAL = LYD_PARSE_STRICT;
    else if (strcmp(name, "LYD_PARSE_OPAQ")               == 0) RETVAL = LYD_PARSE_OPAQ;
    else if (strcmp(name, "LYD_PARSE_NO_STATE")           == 0) RETVAL = LYD_PARSE_NO_STATE;
    else if (strcmp(name, "LYD_PARSE_ORDERED")            == 0) RETVAL = LYD_PARSE_ORDERED;
    else if (strcmp(name, "LYD_PARSE_SUBTREE")            == 0) RETVAL = LYD_PARSE_SUBTREE;
    else if (strcmp(name, "LYD_PARSE_WHEN_TRUE")          == 0) RETVAL = LYD_PARSE_WHEN_TRUE;
    else if (strcmp(name, "LYD_PARSE_NO_NEW")             == 0) RETVAL = LYD_PARSE_NO_NEW;
    else if (strcmp(name, "LYD_PARSE_STORE_ONLY")         == 0) RETVAL = LYD_PARSE_STORE_ONLY;
    else if (strcmp(name, "LYD_PARSE_JSON_NULL")          == 0) RETVAL = LYD_PARSE_JSON_NULL;
    else if (strcmp(name, "LYD_PARSE_JSON_STRING_DATATYPES") == 0) RETVAL = LYD_PARSE_JSON_STRING_DATATYPES;
    /* validate */
    else if (strcmp(name, "LYD_VALIDATE_NO_STATE")    == 0) RETVAL = LYD_VALIDATE_NO_STATE;
    else if (strcmp(name, "LYD_VALIDATE_PRESENT")     == 0) RETVAL = LYD_VALIDATE_PRESENT;
    else if (strcmp(name, "LYD_VALIDATE_NOT_FINAL")   == 0) RETVAL = LYD_VALIDATE_NOT_FINAL;
    else if (strcmp(name, "LYD_VALIDATE_MULTI_ERROR") == 0) RETVAL = LYD_VALIDATE_MULTI_ERROR;
    else if (strcmp(name, "LYD_VALIDATE_OPERATIONAL") == 0) RETVAL = LYD_VALIDATE_OPERATIONAL;
    else if (strcmp(name, "LYD_VALIDATE_NO_DEFAULTS") == 0) RETVAL = LYD_VALIDATE_NO_DEFAULTS;
    /* print */
    else if (strcmp(name, "LYD_PRINT_WITHSIBLINGS")  == 0) RETVAL = LYD_PRINT_WITHSIBLINGS;
    else if (strcmp(name, "LYD_PRINT_SHRINK")        == 0) RETVAL = LYD_PRINT_SHRINK;
    else if (strcmp(name, "LYD_PRINT_KEEPEMPTYCONT") == 0) RETVAL = LYD_PRINT_KEEPEMPTYCONT;
    else if (strcmp(name, "LYD_PRINT_WD_EXPLICIT")   == 0) RETVAL = LYD_PRINT_WD_EXPLICIT;
    else if (strcmp(name, "LYD_PRINT_WD_TRIM")       == 0) RETVAL = LYD_PRINT_WD_TRIM;
    else if (strcmp(name, "LYD_PRINT_WD_ALL")        == 0) RETVAL = LYD_PRINT_WD_ALL;
    else if (strcmp(name, "LYD_PRINT_WD_ALL_TAG")    == 0) RETVAL = LYD_PRINT_WD_ALL_TAG;
    else if (strcmp(name, "LYD_PRINT_WD_IMPL_TAG")   == 0) RETVAL = LYD_PRINT_WD_IMPL_TAG;
    /* format */
    else if (strcmp(name, "LYD_XML")      == 0) RETVAL = LYD_XML;
    else if (strcmp(name, "LYD_JSON")     == 0) RETVAL = LYD_JSON;
    else if (strcmp(name, "LYS_IN_YANG")  == 0) RETVAL = LYS_IN_YANG;
    else if (strcmp(name, "LYS_IN_YIN")   == 0) RETVAL = LYS_IN_YIN;
    /* err */
    else if (strcmp(name, "LY_SUCCESS")   == 0) RETVAL = (unsigned int)LY_SUCCESS;
    else if (strcmp(name, "LY_EMEM")      == 0) RETVAL = (unsigned int)LY_EMEM;
    else if (strcmp(name, "LY_ESYS")      == 0) RETVAL = (unsigned int)LY_ESYS;
    else if (strcmp(name, "LY_EINVAL")    == 0) RETVAL = (unsigned int)LY_EINVAL;
    else if (strcmp(name, "LY_EEXIST")    == 0) RETVAL = (unsigned int)LY_EEXIST;
    else if (strcmp(name, "LY_ENOTFOUND") == 0) RETVAL = (unsigned int)LY_ENOTFOUND;
    else if (strcmp(name, "LY_EINT")      == 0) RETVAL = (unsigned int)LY_EINT;
    else if (strcmp(name, "LY_EVALID")    == 0) RETVAL = (unsigned int)LY_EVALID;
    else if (strcmp(name, "LY_EDENIED")   == 0) RETVAL = (unsigned int)LY_EDENIED;
    else if (strcmp(name, "LY_ENOT")      == 0) RETVAL = (unsigned int)LY_ENOT;
    else if (strcmp(name, "LY_EOTHER")    == 0) RETVAL = (unsigned int)LY_EOTHER;
    else if (strcmp(name, "LY_EPLUGIN")   == 0) RETVAL = (unsigned int)LY_EPLUGIN;
    else croak("YANG::XS: unknown constant name '%s'", name);
  OUTPUT:
    RETVAL

# ================================================================== #
MODULE = YANG::XS    PACKAGE = YANG::XS::Context

SV *
_new(class, search_dir, options)
    const char *class
    SV *search_dir
    unsigned int options
  PREINIT:
    struct ly_ctx *ctx = NULL;
    LY_ERR err;
    const char *sd = NULL;
  CODE:
    if (SvOK(search_dir)) sd = SvPV_nolen(search_dir);
    /* Enable full error-chain storage up front so $ctx->last_errors works
     * as the spec promises (revision 3 §4.1). We still reset the chain at
     * the start of each parse/validate to keep it scoped.
     *
     * We deliberately do *not* set LY_LOLOG — letting libyang print to
     * stderr while errors are *also* exposed via exceptions just creates
     * noise in test output and user programs. Errors are still available
     * via $ctx->last_errors and in the thrown YANG::XS::Error. */
    ly_log_options(LY_LOSTORE);
    err = ly_ctx_new(sd, (uint16_t)options, &ctx);
    if (err != LY_SUCCESS || !ctx) {
        throw_ly_error(aTHX_ NULL, err, "ly_ctx_new failed");
    }
    RETVAL = newSV(0);
    sv_setref_pv(RETVAL, class, (void*)ctx);
  OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
  PREINIT:
    struct ly_ctx *ctx;
  CODE:
    if (SvROK(self) && SvIOK(SvRV(self))) {
        ctx = INT2PTR(struct ly_ctx*, SvIV(SvRV(self)));
        if (ctx) ly_ctx_destroy(ctx);
    }

unsigned int
get_options(ctx)
    struct ly_ctx *ctx
  CODE:
    RETVAL = (unsigned int)ly_ctx_get_options(ctx);
  OUTPUT:
    RETVAL

void
set_options(ctx, options)
    struct ly_ctx *ctx
    unsigned int options
  PREINIT:
    LY_ERR err;
  CODE:
    err = ly_ctx_set_options(ctx, (uint16_t)options);
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_ctx_set_options failed");

void
unset_options(ctx, options)
    struct ly_ctx *ctx
    unsigned int options
  PREINIT:
    LY_ERR err;
  CODE:
    err = ly_ctx_unset_options(ctx, (uint16_t)options);
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_ctx_unset_options failed");

void
_add_search_path(ctx, path)
    struct ly_ctx *ctx
    const char *path
  PREINIT:
    LY_ERR err;
  CODE:
    err = ly_ctx_set_searchdir(ctx, path);
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_ctx_set_searchdir failed");

void
_clear_search_paths(ctx)
    struct ly_ctx *ctx
  PREINIT:
    LY_ERR err;
  CODE:
    err = ly_ctx_unset_searchdir(ctx, NULL);
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_ctx_unset_searchdir failed");

void
_search_paths(ctx)
    struct ly_ctx *ctx
  PREINIT:
    const char * const *paths;
    int i;
  PPCODE:
    paths = ly_ctx_get_searchdirs(ctx);
    if (paths) {
        for (i = 0; paths[i]; i++) {
            XPUSHs(sv_2mortal(newSVpv(paths[i], 0)));
        }
    }

SV *
_load_module(ctx, name, revision, features_av)
    struct ly_ctx *ctx
    const char *name
    SV *revision
    SV *features_av
  PREINIT:
    const char *rev = NULL;
    const char **features = NULL;
    const struct lys_module *mod;
    AV *av;
    int nfeat = 0;
    int i;
  CODE:
    ctx_clear_errors(ctx);
    if (SvOK(revision)) rev = SvPV_nolen(revision);
    if (SvROK(features_av) && SvTYPE(SvRV(features_av)) == SVt_PVAV) {
        av = (AV*)SvRV(features_av);
        nfeat = (int)av_len(av) + 1;
        if (nfeat > 0) {
            Newxz(features, nfeat + 1, const char *);
            for (i = 0; i < nfeat; i++) {
                SV **elem = av_fetch(av, i, 0);
                if (elem && SvOK(*elem))
                    features[i] = SvPV_nolen(*elem);
            }
            features[nfeat] = NULL;
        }
    }
    mod = ly_ctx_load_module(ctx, name, rev, features);
    if (features) Safefree(features);
    if (!mod) {
        throw_ly_error(aTHX_ ctx, LY_ENOTFOUND, "ly_ctx_load_module failed");
    }
    RETVAL = newSV(0);
    sv_setref_pv(RETVAL, "YANG::XS::Module", (void*)mod);
  OUTPUT:
    RETVAL

SV *
_parse_module_string(ctx, source, format)
    struct ly_ctx *ctx
    const char *source
    const char *format
  PREINIT:
    struct lys_module *mod = NULL;
    struct ly_in *in = NULL;
    LYS_INFORMAT fmt;
    LY_ERR err;
  CODE:
    ctx_clear_errors(ctx);
    fmt = lys_informat_from_name(format);
    if (fmt == LYS_IN_UNKNOWN) croak("unknown schema format '%s' (expected 'yang' or 'yin')", format);
    err = ly_in_new_memory(source, &in);
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_in_new_memory failed");
    err = lys_parse(ctx, in, fmt, NULL, &mod);
    ly_in_free(in, 0);
    if (err != LY_SUCCESS || !mod) throw_ly_error(aTHX_ ctx, err, "lys_parse failed");
    RETVAL = newSV(0);
    sv_setref_pv(RETVAL, "YANG::XS::Module", (void*)mod);
  OUTPUT:
    RETVAL

SV *
_parse_module_file(ctx, path, format)
    struct ly_ctx *ctx
    const char *path
    const char *format
  PREINIT:
    struct lys_module *mod = NULL;
    struct ly_in *in = NULL;
    LYS_INFORMAT fmt;
    LY_ERR err;
  CODE:
    ctx_clear_errors(ctx);
    fmt = lys_informat_from_name(format);
    if (fmt == LYS_IN_UNKNOWN) croak("unknown schema format '%s'", format);
    err = ly_in_new_filepath(path, 0, &in);
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_in_new_filepath failed");
    err = lys_parse(ctx, in, fmt, NULL, &mod);
    ly_in_free(in, 0);
    if (err != LY_SUCCESS || !mod) throw_ly_error(aTHX_ ctx, err, "lys_parse failed");
    RETVAL = newSV(0);
    sv_setref_pv(RETVAL, "YANG::XS::Module", (void*)mod);
  OUTPUT:
    RETVAL

SV *
_get_module(ctx, name, revision)
    struct ly_ctx *ctx
    const char *name
    SV *revision
  PREINIT:
    const char *rev = NULL;
    const struct lys_module *mod;
  CODE:
    if (SvOK(revision)) rev = SvPV_nolen(revision);
    if (rev) mod = ly_ctx_get_module(ctx, name, rev);
    else     mod = ly_ctx_get_module_latest(ctx, name);
    if (!mod) XSRETURN_UNDEF;
    RETVAL = newSV(0);
    sv_setref_pv(RETVAL, "YANG::XS::Module", (void*)mod);
  OUTPUT:
    RETVAL

void
_modules(ctx)
    struct ly_ctx *ctx
  PREINIT:
    uint32_t idx = 0;
    const struct lys_module *mod;
    SV *sv;
  PPCODE:
    while ((mod = ly_ctx_get_module_iter(ctx, &idx))) {
        sv = newSV(0);
        sv_setref_pv(sv, "YANG::XS::Module", (void*)mod);
        XPUSHs(sv_2mortal(sv));
    }

void
_last_errors(ctx)
    struct ly_ctx *ctx
  PREINIT:
    const struct ly_err_item *it;
  PPCODE:
    for (it = ly_err_first(ctx); it; it = it->next) {
        XPUSHs(sv_2mortal(err_item_to_sv(aTHX_ it)));
    }

void
clear_errors(ctx)
    struct ly_ctx *ctx
  CODE:
    ctx_clear_errors(ctx);

# --- Internal: parse + (optionally) validate data, return Data or undef ---

SV *
_parse_data(self_sv, ctx, input, format, parse_options, validate_options, is_file)
    SV *self_sv
    struct ly_ctx *ctx
    const char *input
    unsigned int format
    unsigned int parse_options
    unsigned int validate_options
    int is_file
  PREINIT:
    struct ly_in *in = NULL;
    struct lyd_node *tree = NULL;
    LY_ERR err;
    char *buf = NULL;
    int subtree_mode;
    SV *root_sv;
  CODE:
    ctx_clear_errors(ctx);
    subtree_mode = (parse_options & LYD_PARSE_SUBTREE) ? 1 : 0;

    if (is_file) {
        err = ly_in_new_filepath(input, 0, &in);
    } else if (subtree_mode) {
        /* Need the buffer alive across multiple parses, so we own a heap
         * copy and free it ourselves in InputSession::DESTROY (avoids
         * mixing libyang's free() with Perl's allocator). */
        buf = savepv(input);
        err = ly_in_new_memory(buf, &in);
        if (err != LY_SUCCESS) Safefree(buf);
    } else {
        err = ly_in_new_memory(input, &in);
    }
    if (err != LY_SUCCESS) throw_ly_error(aTHX_ ctx, err, "ly_in_new_* failed");

    err = lyd_parse_data(ctx, NULL, in, (LYD_FORMAT)format,
                         (uint32_t)parse_options, (uint32_t)validate_options,
                         &tree);

    if (!subtree_mode) {
        ly_in_free(in, 0);
        if (err != LY_SUCCESS) {
            if (tree) lyd_free_all(tree);
            throw_ly_error(aTHX_ ctx, err, "lyd_parse_data failed");
        }
        RETVAL = data_wrap(aTHX_ "YANG::XS::Data", tree, 1, self_sv, NULL);
    } else {
        /* LYD_PARSE_SUBTREE: LY_ENOT means "more siblings follow",
         * LY_SUCCESS means "this was the last subtree". */
        if (err != LY_SUCCESS && err != LY_ENOT) {
            if (tree) lyd_free_all(tree);
            ly_in_free(in, is_file ? 1 : 0);
            if (buf) Safefree(buf);
            throw_ly_error(aTHX_ ctx, err, "lyd_parse_data failed");
        }
        if (!tree) {
            /* Empty input — nothing to iterate. */
            ly_in_free(in, is_file ? 1 : 0);
            if (buf) Safefree(buf);
            XSRETURN_UNDEF;
        }
        root_sv = data_wrap(aTHX_ "YANG::XS::Data", tree, 1, self_sv, NULL);
        {
            SV *sess_rv = input_session_wrap(aTHX_ in, buf,
                (LYD_FORMAT)format,
                (uint32_t)parse_options,
                (uint32_t)validate_options,
                is_file ? 1 : 0,
                (err == LY_ENOT) ? 1 : 0);
            HV *hv = (HV*)SvRV(root_sv);
            (void)hv_stores(hv, DATA_KEY_IN_SESSION, sess_rv);
        }
        RETVAL = root_sv;
    }
  OUTPUT:
    RETVAL

# --- Validate without returning tree, just a boolean ---

int
_check_data(self_sv, ctx, input, format, parse_options, validate_options, is_file)
    SV *self_sv
    struct ly_ctx *ctx
    const char *input
    unsigned int format
    unsigned int parse_options
    unsigned int validate_options
    int is_file
  PREINIT:
    struct ly_in *in = NULL;
    struct lyd_node *tree = NULL;
    LY_ERR err;
  CODE:
    PERL_UNUSED_VAR(self_sv);
    ctx_clear_errors(ctx);
    if (is_file) {
        err = ly_in_new_filepath(input, 0, &in);
    } else {
        err = ly_in_new_memory(input, &in);
    }
    if (err != LY_SUCCESS) { RETVAL = 0; goto out; }

    err = lyd_parse_data(ctx, NULL, in, (LYD_FORMAT)format,
                         (uint32_t)parse_options, (uint32_t)validate_options,
                         &tree);
    ly_in_free(in, 0);
    if (tree) lyd_free_all(tree);
    RETVAL = (err == LY_SUCCESS) ? 1 : 0;
  out:
  OUTPUT:
    RETVAL

# ================================================================== #
MODULE = YANG::XS    PACKAGE = YANG::XS::Module

const char *
name(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->name;
  OUTPUT:
    RETVAL

SV *
namespace(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->ns ? newSVpv(mod->ns, 0) : newSV(0);
  OUTPUT:
    RETVAL

SV *
prefix(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->prefix ? newSVpv(mod->prefix, 0) : newSV(0);
  OUTPUT:
    RETVAL

SV *
revision(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->revision ? newSVpv(mod->revision, 0) : newSV(0);
  OUTPUT:
    RETVAL

SV *
description(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->dsc ? newSVpv(mod->dsc, 0) : newSV(0);
  OUTPUT:
    RETVAL

SV *
org(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->org ? newSVpv(mod->org, 0) : newSV(0);
  OUTPUT:
    RETVAL

SV *
contact(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->contact ? newSVpv(mod->contact, 0) : newSV(0);
  OUTPUT:
    RETVAL

SV *
filepath(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->filepath ? newSVpv(mod->filepath, 0) : newSV(0);
  OUTPUT:
    RETVAL

int
is_implemented(mod)
    const struct lys_module *mod
  CODE:
    RETVAL = mod->implemented ? 1 : 0;
  OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
  CODE:
    PERL_UNUSED_VAR(self);
    /* Modules are borrowed; freed by the context. */

# ================================================================== #
MODULE = YANG::XS    PACKAGE = YANG::XS::Data

SV *
_to_string(self, format, options)
    SV *self
    unsigned int format
    unsigned int options
  PREINIT:
    struct lyd_node *node;
    char *out = NULL;
    LY_ERR err;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    err = lyd_print_mem(&out, node, (LYD_FORMAT)format, (uint32_t)options);
    if (err != LY_SUCCESS) {
        if (out) free(out);
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_print_mem failed");
    }
    RETVAL = newSVpv(out ? out : "", 0);
    if (out) free(out);
  OUTPUT:
    RETVAL

void
_to_file(self, path, format, options)
    SV *self
    const char *path
    unsigned int format
    unsigned int options
  PREINIT:
    struct lyd_node *node;
    LY_ERR err;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    err = lyd_print_path(path, node, (LYD_FORMAT)format,
                         (uint32_t)options | LYD_PRINT_WITHSIBLINGS);
    if (err != LY_SUCCESS) {
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_print_path failed");
    }

SV *
_to_hashref(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    RETVAL = tree_to_perl(aTHX_ node);
  OUTPUT:
    RETVAL

void
_validate(self, validate_options)
    SV *self
    unsigned int validate_options
  PREINIT:
    struct lyd_node *node;
    struct ly_ctx *ctx;
    LY_ERR err;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    ctx  = data_ctx(aTHX_ self);
    ctx_clear_errors(ctx);
    err = lyd_validate_all(&node, ctx, (uint32_t)validate_options, NULL);
    if (err != LY_SUCCESS) {
        throw_ly_error(aTHX_ ctx, err, "lyd_validate_all failed");
    }

int
_is_valid(self, validate_options)
    SV *self
    unsigned int validate_options
  PREINIT:
    struct lyd_node *node;
    struct ly_ctx *ctx;
    LY_ERR err;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    ctx  = data_ctx(aTHX_ self);
    ctx_clear_errors(ctx);
    err = lyd_validate_all(&node, ctx, (uint32_t)validate_options, NULL);
    RETVAL = (err == LY_SUCCESS) ? 1 : 0;
  OUTPUT:
    RETVAL

SV *
path(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
    char *p;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    p = lyd_path(node, LYD_PATH_STD, NULL, 0);
    if (!p) XSRETURN_UNDEF;
    RETVAL = newSVpv(p, 0);
    free(p);
  OUTPUT:
    RETVAL

SV *
_schema_name(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    if (!node->schema) XSRETURN_UNDEF;
    RETVAL = newSVpv(node->schema->name, 0);
  OUTPUT:
    RETVAL

SV *
_schema_module_name(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    if (!node->schema || !node->schema->module) XSRETURN_UNDEF;
    RETVAL = newSVpv(node->schema->module->name, 0);
  OUTPUT:
    RETVAL

unsigned int
_schema_nodetype(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    if (!node->schema) XSRETURN_UNDEF;
    RETVAL = (unsigned int)node->schema->nodetype;
  OUTPUT:
    RETVAL

SV *
raw_value(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
    const char *s;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    if (!node->schema ||
        !(node->schema->nodetype & (LYS_LEAF | LYS_LEAFLIST))) {
        XSRETURN_UNDEF;
    }
    s = lyd_get_value(node);
    RETVAL = newSVpv(s ? s : "", 0);
  OUTPUT:
    RETVAL

SV *
value(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    RETVAL = term_value_to_sv(aTHX_ node);
  OUTPUT:
    RETVAL

void
_set_value(self, value_str)
    SV *self
    const char *value_str
  PREINIT:
    struct lyd_node *node;
    LY_ERR err;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    if (!node->schema ||
        !(node->schema->nodetype & (LYS_LEAF | LYS_LEAFLIST))) {
        croak("set_value: not a leaf or leaf-list");
    }
    err = lyd_change_term(node, value_str);
    if (err != LY_SUCCESS && err != LY_ENOT /* same value */) {
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_change_term failed");
    }

void
_children(self)
    SV *self
  PREINIT:
    struct lyd_node *node, *kid;
    SV *ctxsv, *rootsv;
  PPCODE:
    node = data_ptr_or_die(aTHX_ self);
    ctxsv  = data_ctx_sv(aTHX_ self);
    rootsv = data_root_sv(aTHX_ self);
    if (node->schema && (node->schema->nodetype & (LYS_CONTAINER | LYS_LIST | LYS_RPC | LYS_ACTION | LYS_NOTIF))) {
        LY_LIST_FOR(((struct lyd_node_inner *)node)->child, kid) {
            XPUSHs(sv_2mortal(data_wrap(aTHX_ "YANG::XS::Data", kid, 0, ctxsv, rootsv)));
        }
    }

SV *
_parent(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
    SV *ctxsv, *rootsv;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    if (!node->parent) XSRETURN_UNDEF;
    ctxsv  = data_ctx_sv(aTHX_ self);
    rootsv = data_root_sv(aTHX_ self);
    RETVAL = data_wrap(aTHX_ "YANG::XS::Data", (struct lyd_node*)node->parent, 0, ctxsv, rootsv);
  OUTPUT:
    RETVAL

SV *
_next_sibling(self)
    SV *self
  PREINIT:
    struct lyd_node *node, *new_tree = NULL;
    SV *ctxsv, *rootsv;
    HV *hv;
    SV **sess_p;
    YangXSInputSession *sess = NULL;
    struct ly_ctx *ctx;
    LY_ERR err;
    SV *new_root;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    /* Lazy subtree iteration: only the root of a subtree-mode parse
     * carries an _in_session, and only that root's next_sibling triggers
     * a fresh parse. Views chain off existing roots and just walk the
     * already-parsed in-memory chain. */
    hv = (HV*)SvRV(self);
    sess_p = hv_fetchs(hv, DATA_KEY_IN_SESSION, 0);
    if (sess_p && SvROK(*sess_p) && SvIOK(SvRV(*sess_p))) {
        sess = INT2PTR(YangXSInputSession*, SvIV(SvRV(*sess_p)));
    }
    if (sess) {
        if (!sess->more_pending) XSRETURN_UNDEF;
        ctx = data_ctx(aTHX_ self);
        ctx_clear_errors(ctx);
        err = lyd_parse_data(ctx, NULL, sess->in, sess->format,
                             sess->parse_opts, sess->validate_opts, &new_tree);
        if (err != LY_SUCCESS && err != LY_ENOT) {
            if (new_tree) lyd_free_all(new_tree);
            throw_ly_error(aTHX_ ctx, err, "lyd_parse_data failed");
        }
        sess->more_pending = (err == LY_ENOT) ? 1 : 0;
        if (!new_tree) XSRETURN_UNDEF;
        ctxsv = data_ctx_sv(aTHX_ self);
        new_root = data_wrap(aTHX_ "YANG::XS::Data", new_tree, 1, ctxsv, NULL);
        /* Move the session ref to the new root so the cursor follows the
         * iteration. The previous root keeps its parsed tree until it
         * goes out of scope, but loses the cursor — so each subtree is
         * iterated exactly once. */
        {
            HV *new_hv = (HV*)SvRV(new_root);
            (void)hv_stores(new_hv, DATA_KEY_IN_SESSION, SvREFCNT_inc(*sess_p));
            (void)hv_delete(hv, DATA_KEY_IN_SESSION,
                            (I32)(sizeof(DATA_KEY_IN_SESSION) - 1), G_DISCARD);
        }
        RETVAL = new_root;
    } else {
        if (!node->next) XSRETURN_UNDEF;
        ctxsv  = data_ctx_sv(aTHX_ self);
        rootsv = data_root_sv(aTHX_ self);
        RETVAL = data_wrap(aTHX_ "YANG::XS::Data", node->next, 0, ctxsv, rootsv);
    }
  OUTPUT:
    RETVAL

void
_siblings(self)
    SV *self
  PREINIT:
    struct lyd_node *node, *cur, *first;
    SV *ctxsv, *rootsv;
  PPCODE:
    node = data_ptr_or_die(aTHX_ self);
    ctxsv  = data_ctx_sv(aTHX_ self);
    rootsv = data_root_sv(aTHX_ self);
    first = node;
    while (first->prev && first->prev->next == first) first = first->prev;
    /* walk to the actual first: libyang prev is a circular-ish link; first found when prev->next != first would break. Use parent-child instead when possible. */
    if (node->parent) {
        first = ((struct lyd_node_inner *)node->parent)->child;
    } else {
        /* top-level chain; rewind via prev while prev->next points here. */
        first = node;
        while (first->prev && first->prev->next) first = first->prev;
    }
    LY_LIST_FOR(first, cur) {
        XPUSHs(sv_2mortal(data_wrap(aTHX_ "YANG::XS::Data", cur, 0, ctxsv, rootsv)));
    }

void
_find_xpath(self, xpath)
    SV *self
    const char *xpath
  PREINIT:
    struct lyd_node *node;
    struct ly_set *set = NULL;
    LY_ERR err;
    uint32_t i;
    SV *ctxsv, *rootsv;
  PPCODE:
    node = data_ptr_or_die(aTHX_ self);
    ctxsv  = data_ctx_sv(aTHX_ self);
    rootsv = data_root_sv(aTHX_ self);
    err = lyd_find_xpath(node, xpath, &set);
    if (err != LY_SUCCESS || !set) {
        if (set) ly_set_free(set, NULL);
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_find_xpath failed");
    }
    for (i = 0; i < set->count; i++) {
        XPUSHs(sv_2mortal(data_wrap(aTHX_ "YANG::XS::Data",
                          (struct lyd_node*)set->dnodes[i], 0, ctxsv, rootsv)));
    }
    ly_set_free(set, NULL);

SV *
_find_path(self, path)
    SV *self
    const char *path
  PREINIT:
    struct lyd_node *node;
    struct lyd_node *found = NULL;
    LY_ERR err;
    SV *ctxsv, *rootsv;
  CODE:
    node = data_ptr_or_die(aTHX_ self);
    ctxsv  = data_ctx_sv(aTHX_ self);
    rootsv = data_root_sv(aTHX_ self);
    err = lyd_find_path(node, path, 0, &found);
    if (err == LY_ENOTFOUND || !found) XSRETURN_UNDEF;
    if (err != LY_SUCCESS) {
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_find_path failed");
    }
    RETVAL = data_wrap(aTHX_ "YANG::XS::Data", found, 0, ctxsv, rootsv);
  OUTPUT:
    RETVAL

SV *
_merge(self, other)
    SV *self
    SV *other
  PREINIT:
    struct lyd_node *a, *b, *copy = NULL;
    LY_ERR err;
    SV *ctxsv;
  CODE:
    a = data_ptr_or_die(aTHX_ self);
    b = data_ptr_or_die(aTHX_ other);
    ctxsv = data_ctx_sv(aTHX_ self);
    {
        err = lyd_dup_siblings(b, NULL, LYD_DUP_RECURSIVE, &copy);
        if (err != LY_SUCCESS) throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_dup_siblings failed");
    }
    err = lyd_merge_siblings(&a, copy, LYD_MERGE_DESTRUCT);
    if (err != LY_SUCCESS) {
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_merge_siblings failed");
    }
    /* Update self's pointer to the (possibly new) head. */
    {
        HV *hv = (HV*)SvRV(self);
        SV **p = hv_fetchs(hv, DATA_KEY_PTR, 0);
        if (p) sv_setiv(*p, PTR2IV(a));
    }
    /* Return self for chaining. */
    SvREFCNT_inc(self);
    RETVAL = self;
    PERL_UNUSED_VAR(ctxsv);
  OUTPUT:
    RETVAL

SV *
_diff(self, other)
    SV *self
    SV *other
  PREINIT:
    struct lyd_node *a, *b, *diff = NULL;
    LY_ERR err;
    SV *ctxsv;
  CODE:
    a = data_ptr_or_die(aTHX_ self);
    b = data_ptr_or_die(aTHX_ other);
    ctxsv = data_ctx_sv(aTHX_ self);
    err = lyd_diff_siblings(a, b, 0, &diff);
    if (err != LY_SUCCESS) {
        throw_ly_error(aTHX_ data_ctx(aTHX_ self), err, "lyd_diff_siblings failed");
    }
    if (!diff) XSRETURN_UNDEF;
    /* The diff is its own owned root, independent of self's tree. */
    RETVAL = data_wrap(aTHX_ "YANG::XS::Data", diff, 1, ctxsv, NULL);
  OUTPUT:
    RETVAL

void
_remove(self)
    SV *self
  PREINIT:
    struct lyd_node *node;
    HV *self_hv, *root_hv, *freed;
    SV **owned_p, **views_p, **pp;
    SV *root_sv;
    AV *views;
    SSize_t i, n;
    int self_is_root;
  CODE:
    self_hv = (HV*)SvRV(self);
    node = data_ptr_or_die(aTHX_ self);

    owned_p = hv_fetchs(self_hv, DATA_KEY_OWNED, 0);
    self_is_root = (owned_p && SvTRUE(*owned_p)) ? 1 : 0;

    /* Removing the root of a multi-rooted forest would leave the
     * surviving siblings unowned (no wrapper would free them). Drop the
     * root wrapper to free the whole forest, or remove a child instead. */
    if (self_is_root && node->next) {
        croak("YANG::XS::Data: cannot remove a root wrapper that has top-level siblings; drop the wrapper to free the forest, or remove a child instead");
    }

    freed = (HV*)sv_2mortal((SV*)newHV());
    collect_subtree_ptrs(aTHX_ freed, node);

    /* Walk the root's view registry, clearing _ptr on every alias whose
     * pointer is in the freed set. Stale weak slots come back as undef
     * and are harmless to leave in the array. */
    root_sv = self_is_root ? self : data_root_sv(aTHX_ self);
    if (SvROK(root_sv) && SvTYPE(SvRV(root_sv)) == SVt_PVHV) {
        root_hv = (HV*)SvRV(root_sv);
        views_p = hv_fetchs(root_hv, DATA_KEY_VIEWS, 0);
        if (views_p && SvROK(*views_p) && SvTYPE(SvRV(*views_p)) == SVt_PVAV) {
            views = (AV*)SvRV(*views_p);
            n = av_len(views) + 1;
            for (i = 0; i < n; i++) {
                SV **slot = av_fetch(views, i, 0);
                HV *vhv;
                SV **vpp;
                struct lyd_node *vnode;
                char keybuf[32];
                int klen;
                if (!slot || !SvOK(*slot) || !SvROK(*slot)) continue;
                vhv = (HV*)SvRV(*slot);
                vpp = hv_fetchs(vhv, DATA_KEY_PTR, 0);
                if (!vpp || !SvOK(*vpp)) continue;
                vnode = INT2PTR(struct lyd_node*, SvIV(*vpp));
                klen = snprintf(keybuf, sizeof keybuf, "%" UVuf, (UV)PTR2IV(vnode));
                if (hv_exists(freed, keybuf, klen)) {
                    sv_setsv(*vpp, &PL_sv_undef);
                }
            }
        }

        /* The root wrapper itself isn't in _views (only views register),
         * so check it explicitly: a view that aliases the root's node
         * (e.g. find_path('/foo') on a single-rooted tree) would invalidate
         * itself above but leave the root with a dangling _ptr — DESTROY
         * would then call lyd_free_all on freed memory. */
        if (!self_is_root) {
            SV **rpp = hv_fetchs(root_hv, DATA_KEY_PTR, 0);
            if (rpp && SvOK(*rpp)) {
                struct lyd_node *rnode = INT2PTR(struct lyd_node*, SvIV(*rpp));
                char keybuf[32];
                int klen = snprintf(keybuf, sizeof keybuf,
                                    "%" UVuf, (UV)PTR2IV(rnode));
                if (hv_exists(freed, keybuf, klen)) {
                    SV **rop = hv_fetchs(root_hv, DATA_KEY_OWNED, 0);
                    sv_setsv(*rpp, &PL_sv_undef);
                    if (rop) sv_setiv(*rop, 0);
                }
            }
        }
    }

    /* Disarm self before freeing so DESTROY's lyd_free_all is a no-op
     * even if invoked from inside lyd_free_tree (it isn't, but the
     * invariant that an invalidated wrapper never frees is worth
     * holding unconditionally). */
    pp = hv_fetchs(self_hv, DATA_KEY_PTR, 0);
    if (pp) sv_setsv(*pp, &PL_sv_undef);
    if (owned_p) sv_setiv(*owned_p, 0);

    /* lyd_free_tree both unlinks from the sibling chain and frees the
     * subtree (per tree_data.h). */
    lyd_free_tree(node);

void
DESTROY(self)
    SV *self
  PREINIT:
    HV *hv;
    SV **pp, **po;
    struct lyd_node *node;
  CODE:
    if (!SvROK(self) || SvTYPE(SvRV(self)) != SVt_PVHV) return;
    hv = (HV*)SvRV(self);
    po = hv_fetchs(hv, DATA_KEY_OWNED, 0);
    pp = hv_fetchs(hv, DATA_KEY_PTR, 0);
    if (pp && SvOK(*pp) && po && SvTRUE(*po)) {
        node = INT2PTR(struct lyd_node*, SvIV(*pp));
        if (node) lyd_free_all(node);
    }

# ================================================================== #
MODULE = YANG::XS    PACKAGE = YANG::XS::Data::_InputSession

void
DESTROY(self)
    SV *self
  PREINIT:
    YangXSInputSession *sess;
  CODE:
    if (!SvROK(self) || !SvIOK(SvRV(self))) return;
    sess = INT2PTR(YangXSInputSession*, SvIV(SvRV(self)));
    if (!sess) return;
    if (sess->in)  ly_in_free(sess->in, sess->destroy_in);
    if (sess->buf) Safefree(sess->buf);
    Safefree(sess);
