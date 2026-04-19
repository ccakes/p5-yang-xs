# CLAUDE.md — notes for future agents

This file is guidance for LLM agents picking up work on `p5-yang-xs`.

## What this project is

A Perl 5 XS binding for [libyang3](https://github.com/CESNET/libyang),
targeting libyang 3.x (≥ 3.0). CLAUDE.md represents the canonical
specification and any architectural or user-facing API changes must be
reviewed by a human and approved before implementing. If making
changes, update the CLAUDE.md so it stays authoritative.

## Repo layout

```
docs/INITIAL-SPEC.md          Authoritative design spec.
Makefile.PL                   EUMM build using `pkg-config libyang`.
typemap                       Minimal opaque-pointer typemaps.
XS.xs                         All XS glue in one file, sectioned by
                              `MODULE = YANG::XS  PACKAGE = …` blocks.
lib/YANG/XS.pm                Loader; installs LY_* / LYD_* constants
                              into YANG::XS and YANG::XS::Constants,
                              exports EMPTY.
lib/YANG/XS/Constants.pm      Pure-Perl Exporter façade over constants
                              defined by XS.
lib/YANG/XS/Empty.pm          Singleton marker for YANG `empty` leaves.
lib/YANG/XS/Error.pm          Structured exception class with overloaded
                              stringification.
lib/YANG/XS/Context.pm        Perl wrapper over the XS ctx methods.
lib/YANG/XS/Module.pm         Read-only module handle; thin POD-only
                              wrapper over the XS accessors.
lib/YANG/XS/Data.pm           High-level data API: from_*/to_*/validate/
                              walk/find/merge/diff; contains the
                              hashref↔JSON bridge.
lib/YANG/XS/Data/RPC.pm       Declared shape for RPC/action/notification
                              handling — currently throws "not yet
                              implemented" (see §"Known gaps" below).
t/                            Test2::V0 suite; `t/yang/example.yang`
                              is the fixture module.
```

## libyang references

Install layout on the dev machine is `/usr/include/libyang/…` and
`/usr/lib/libyang.so.*`. Key headers, with upstream docs URLs:

* [`libyang.h`](https://netopeer.liberouter.org/doc/libyang/master/html/libyang_8h.html) — umbrella header; every other header is included via it.
* [`context.h`](https://netopeer.liberouter.org/doc/libyang/master/html/context_8h.html) — `ly_ctx_new`, `ly_ctx_destroy`, searchdir management, `ly_ctx_load_module`, module iteration. Defines `LY_CTX_*` option bits.
* [`parser_schema.h`](https://netopeer.liberouter.org/doc/libyang/master/html/parser__schema_8h.html) — `lys_parse` and the `LYS_IN_YANG` / `LYS_IN_YIN` input formats.
* [`parser_data.h`](https://netopeer.liberouter.org/doc/libyang/master/html/parser__data_8h.html) — `lyd_parse_data`, `lyd_parse_data_mem`, `lyd_parse_op`; `LYD_PARSE_*` and `LYD_VALIDATE_*` flags. We currently use `lyd_parse_data` (not `lyd_parse_op`); see "Known gaps".
* [`printer_data.h`](https://netopeer.liberouter.org/doc/libyang/master/html/printer__data_8h.html) — `lyd_print_mem`, `lyd_print_path`; `LYD_PRINT_*` flags.
* [`tree_data.h`](https://netopeer.liberouter.org/doc/libyang/master/html/tree__data_8h.html) — `struct lyd_node{,_inner,_term}`, `lyd_get_value`, `lyd_change_term`, `lyd_find_path`, `lyd_find_xpath`, `lyd_merge_siblings`, `lyd_diff_siblings`, `lyd_free_all`.
* [`tree_schema.h`](https://netopeer.liberouter.org/doc/libyang/master/html/tree__schema_8h.html) — `struct lys_module`, `struct lysc_node{,_leaf,_list,…}`, `LY_DATA_TYPE` enum, `LYS_*` nodetype bits used to pattern-match in `term_value_to_sv` and `append_child`.
* [`log.h`](https://netopeer.liberouter.org/doc/libyang/master/html/log_8h.html) — `ly_log_options` (`LY_LOLOG`, `LY_LOSTORE`, `LY_LOSTORE_LAST`), `ly_err_first/last/clean`, `struct ly_err_item`, `LY_ERR` / `LY_VECODE` codes.
* [`version.h`](https://netopeer.liberouter.org/doc/libyang/master/html/version_8h.html) — `LY_VERSION` string used by `YANG::XS::libyang_version()`. Note this header is not pulled in by `libyang/libyang.h` on this libyang build — we include it explicitly.

Values and names here track libyang upstream; when adding bindings against
a new API, first `grep -n` in `/usr/include/libyang/` to confirm the
current signature rather than trusting older doc URLs.

## Design choices & trade-offs

### One XS file, many `PACKAGE=` blocks
All glue is in `XS.xs`, split into `MODULE = YANG::XS  PACKAGE = …`
sections per target class. Each Perl submodule `require YANG::XS` so the
XS bootstrap runs once; class-specific XS methods are installed into the
right package by xsubpp. **Trade-off:** one large XS file is less modular
than per-class `XS/*.xs`, but keeps all the C-level helpers
(`data_ptr`, `data_wrap`, `term_value_to_sv`, `append_child`,
`err_item_to_sv`, `throw_ly_error`) in one compile unit so they can be
`static` and inlined.

### Object representation
* `YANG::XS::Context` — blessed scalar ref whose `SvIV(SvRV(self))` holds
  `struct ly_ctx *`. `DESTROY` calls `ly_ctx_destroy`.
* `YANG::XS::Module` — same shape, but the pointer is *borrowed* — the
  context owns the memory. `DESTROY` is a no-op.
* `YANG::XS::Data` — blessed **hashref** with up to six keys:
  * `_ptr`        — `IV(struct lyd_node *)`; cleared to undef when the
                    node is freed by `remove()`.
  * `_owned`      — `1` on the root wrapper (its DESTROY calls
                    `lyd_free_all`); `0` on every view.
  * `_ctx`        — a refcount-bumping ref to the owning `YANG::XS::Context`.
  * `_root`       — *views only* — a refcount-bumping ref to the root
                    wrapper of the tree the view points into. Roots have
                    no `_root`.
  * `_views`      — *roots only, lazy* — arrayref of weak refs to every
                    live view of this tree. `remove()` walks it to clear
                    `_ptr` on every alias inside the freed subtree;
                    stale slots come back as undef and are skipped.
  * `_in_session` — *subtree-iter roots only* — refcount-bumping ref to a
                    `YANG::XS::Data::_InputSession` holding the libyang
                    `ly_in *` and the parse parameters, so
                    `next_sibling` can lazily parse the next sibling
                    subtree from the same input. The session moves to
                    the new root on each `next_sibling` call.

The hashref form (instead of the scalar-ref form used for contexts and
modules) is deliberate: Data wrappers need to carry an `_owned` flag and
strong references to both the context and (for views) the root so
neither can be freed out from under a live view. **Trade-off:** slightly
more memory per wrapper than a bare `sv_setref_pv`, but far simpler and
safer than stashing keepalives inside magic.

### Error handling — `LY_LOSTORE`, not `LY_LOSTORE_LAST`
On context creation we call `ly_log_options(LY_LOSTORE)` (without
`LY_LOLOG`). That means:

1. The error *chain* is preserved across multiple errors from a single
   libyang call, so `$ctx->last_errors` can return all of them.
2. libyang does **not** also print errors to stderr — we expose them via
   exceptions and `last_errors`, and printing would duplicate that.
3. We call `ly_err_clean(ctx, NULL)` at the start of every parse /
   validate / `check_*` so the chain is scoped to the most recent
   operation and can't grow unbounded.

This is the explicit opinionation called out in spec §9.2. The
alternative — exposing libyang's logging flags and letting callers manage
them — was rejected in the spec.

### Exceptions throw blessed refs via `croak_sv`
`throw_ly_error()` in XS builds a `YANG::XS::Error` and passes it to
`croak_sv(sv_2mortal(err))`. This gives `die` a blessed object, which
works with `eval {} … $@`, `Try::Tiny`, and overloaded stringification.
The older pattern of `sv_setsv(ERRSV, …); croak(NULL)` was considered and
rejected — `croak_sv` is the documented modern API.

### Type coercion
`term_value_to_sv` switches on `lysc_type->basetype` (`LY_TYPE_*`) and
produces the Perl type from spec §6.2:

* Integers ≤ 32-bit → native `IV` / `UV`.
* 64-bit integers → `Math::BigInt` (callback via `call_method`).
* `decimal64` → `Math::BigFloat`.
* `boolean` → `JSON::PP::true` / `JSON::PP::false` (callback via
  `call_pv`).
* `empty` → `YANG::XS::Empty->instance`.
* `bits` → arrayref (splits libyang's space-separated canonical form).
* Everything else → Perl string.

**Trade-off:** Calling back into Perl for every int64/decimal64/boolean
leaf is slow. If profiling shows this is hot, cache the class stashes
and method refs in BOOT and call them directly. For now, correctness
trumps raw speed.

### `from_hashref` goes through JSON
Rather than walk a Perl hashref and call `lyd_new_path`/`lyd_new_inner`
etc. per node, `from_hashref` serialises the input to RFC 7951 JSON and
feeds it to `lyd_parse_data_mem`. Before encoding, `_prep_for_json`
walks the structure to:

* Replace `YANG::XS::Empty` instances with `[undef]` (RFC 7951's
  encoding of empty-typed leaves).
* Stringify `Math::BigInt` / `Math::BigFloat` so they are emitted as
  *quoted* JSON (RFC 7951 mandates quoted strings for
  `int64`/`uint64`/`decimal64` to avoid IEEE-754 precision loss).

**Trade-off:** the JSON bridge is simple, reuses libyang's well-tested
parser, and picks up defaults and type validation for free. The cost is
an extra JSON encode + parse per construction, and no cleanly-surfaced
error path when the Perl structure is malformed before libyang even
sees it. If callers need sub-millisecond construction, hand-rolling an
XS walker that calls `lyd_new_path2` is the next step.

### Constants: one XS lookup, many Perl wrappers
A single XS `_const($name)` returns the numeric value for any known
name; `lib/YANG/XS.pm` iterates the full list at `require` time and
installs one Perl subroutine per constant in both `YANG::XS::` and
`YANG::XS::Constants::`. **Trade-off:** one C function with ~45
`strcmp`s is noisier to read than 45 separate XS functions, but
xsubpp's single-line `CODE:` form is rejected by the parser, and 45
fully-expanded XS stubs bloat the file. The lookup is only run once per
constant at module-load time.

### Destruction ordering
Lifetime is managed entirely through Perl's ordinary SV refcount GC —
there's no hand-rolled refcount anywhere:

* **Context outlives data.** Every `YANG::XS::Data` wrapper holds a
  refcount-bumping ref to its `YANG::XS::Context` via `_ctx`, so the
  context cannot be freed while any wrapper for its tree is alive.
* **Root outlives views.** Every *view* (non-owning wrapper produced by
  `find_path`, `find_xpath`, `children`, `parent`, `next_sibling`,
  `siblings`) holds a refcount-bumping ref to the owning root wrapper
  via `_root`. The root's `lyd_free_all` DESTROY therefore only runs
  after the user's root variable *and* every live view of the tree have
  dropped — there's no order users need to respect.
* **Views have a no-op DESTROY.** Only the root frees the tree; views
  just decrement refcounts on `_ctx` and `_root` when they go out of
  scope. Adding work to the view DESTROY would risk freeing the tree
  more than once.

Views chained from other views don't pile up: when a new view is spawned
from an existing view, `data_root_sv()` returns the *original* root SV
(not the intermediate view), so every view in the tree refs the root
directly. Module handles are borrowed and also have no-op `DESTROY`s.

`lyd_merge_siblings` is called with `LYD_MERGE_DESTRUCT` on a duplicate
of the other tree, so `$self->merge($other)` leaves `$other`'s own
wrapper's pointer valid and independent. `diff()` returns a *new* owned
root with no `_root` — the diff tree is independent of the inputs and
survives them.

**`remove()` and alias invalidation.** `$node->remove` calls
`lyd_free_tree` (which both unlinks and frees), but first walks the
root's `_views` weak-ref registry and clears `_ptr` on every wrapper
that pointed inside the freed subtree. Subsequent method calls on those
invalidated wrappers throw `"node has been removed"` via the
`data_ptr_or_die` helper used by every stateful XS method. The DESTROY
path uses the lenient `data_ptr` and treats a cleared `_ptr` as a
no-op, so an invalidated wrapper just decrements its keepalive refs
when it goes out of scope. `remove()` on a root with top-level
siblings throws — drop the root wrapper to free the forest, or remove
a child instead.

## Known gaps

Everything below is declared in POD and called out as "not yet
implemented" in code. Picking any of these up is a reasonable next task.

* **RPC / action / notification parsing** (`lib/YANG/XS/Data/RPC.pm`).
  The class shape exists but `from_xml`/`from_json`/`build_reply` etc.
  throw a `YANG::XS::Error` with a clear "not yet implemented" message.
  The missing piece is XS bindings for
  [`lyd_parse_op`](https://netopeer.liberouter.org/doc/libyang/master/html/parser__data_8h.html#a3f6e5e4f3c2c5b7b3c6c3e5f3c5c5c5c)
  and the `LYD_TYPE_*` operation-kind enum, plus a wrapper that
  remembers the source request on replies.
* **Rich `schema_node` wrapper.** `$data->schema_node` currently
  returns a small hashref with `name`, `module_name`, and `nodetype`.
  A proper `YANG::XS::Schema::Node` class (exposing type info,
  constraints, mandatoriness, leafref targets, etc.) would be a
  natural next class.
* **Module introspection: `features`, `imports`.** `YANG::XS::Module`
  has most scalar accessors but not these list-valued ones. They need
  walking `lys_module->parsed->imports` and `lys_module->compiled->…`
  feature lists.

## Memory checking

`scripts/valgrind-check.sh` runs the test suite (or specific tests) under
valgrind and only flags real errors — Invalid reads/writes/frees,
definitely-lost bytes, or test crashes. It filters out the well-known
Perl interpreter noise (`Perl_Slab_Alloc` possibly-lost, GC
"Conditional jump on uninitialised value") so a clean run actually
means clean. Run after any change that touches `XS.xs` or wrapper
lifetime, especially when adding or modifying view-producing methods,
DESTROY paths, or anything that calls `lyd_free_*`.

```
scripts/valgrind-check.sh                     # all tests
scripts/valgrind-check.sh t/13-remove.t       # specific test(s)
scripts/valgrind-check.sh -v t/13-remove.t    # also dump full log
```

## When writing XS

* `xsubpp` rejects compact single-line `CODE:`/`OUTPUT:` forms — spread
  each `XSUB` over multiple lines.
* Every sub with a `RETVAL` needs a matching `OUTPUT: RETVAL`.
* When croaking a blessed exception, use `croak_sv(sv_2mortal(obj))` —
  don't hand-roll `sv_setsv(ERRSV, …); croak(NULL)`.
* `lyd_path` returns `malloc`'d memory; copy then `free()`, don't
  `Safefree`.
* When calling back into Perl from XS (e.g. `Math::BigInt->new`), the
  full `ENTER/SAVETMPS/PUSHMARK/…/FREETMPS/LEAVE` dance is mandatory.
  See the `term_value_to_sv` block for a copy-pasteable template.

