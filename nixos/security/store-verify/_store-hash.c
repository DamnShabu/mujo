#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <openssl/evp.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#define IO_BUF_SIZE (256u * 1024u)
#define STAGE_BUF_SIZE (64u * 1024u)
#define MAX_DEPTH 4096u

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct { const char *p; size_t len; } Slice;
typedef struct { char *full; size_t full_len, name_len; } Subdir;
typedef struct { const char *path; uint8_t *digest; } FileTask;
typedef struct { EVP_MD_CTX *ctx; size_t len; char buf[STAGE_BUF_SIZE]; } Stage;

typedef struct {
    char *path, *fnames_buf, **files;
    size_t nfiles;
    uint8_t (*file_digests)[32];
    EVP_MD_CTX *outer_ctx;
    uint8_t digest[32];
} StorePath;

typedef struct {
    StorePath *paths;
    size_t npaths, ntasks;
    FileTask *tasks;
    const EVP_MD *md;
    _Atomic size_t next_idx;
    _Atomic int had_error;
} WorkState;

typedef struct {
    Buf meta, fnames;
    size_t *foffs, nfiles, fcap;
} WalkAcc;

static int fail(const char *ctx, const char *detail) {
    if (detail) fprintf(stderr, "mujo-store-hash: %s: %s\n", ctx, detail);
    else fprintf(stderr, "mujo-store-hash: %s\n", ctx);
    return -1;
}

static int buf_reserve(Buf *b, size_t extra) {
    if (extra > SIZE_MAX - b->len) { errno = ENOMEM; return -1; }
    size_t need = b->len + extra;
    if (need <= b->cap) return 0;
    size_t ncap = b->cap ? b->cap : 4096;
    while (ncap < need) ncap = (ncap > SIZE_MAX / 2) ? need : ncap * 2;
    char *np = realloc(b->ptr, ncap);
    if (!np) return -1;
    b->ptr = np;
    b->cap = ncap;
    return 0;
}

static int buf_append(Buf *b, const void *data, size_t len) {
    if (buf_reserve(b, len) != 0) return -1;
    if (len > 0) { memcpy(b->ptr + b->len, data, len); b->len += len; }
    return 0;
}

static char mode_type_char(mode_t m) {
    if (S_ISREG(m)) return 'f';
    if (S_ISDIR(m)) return 'd';
    if (S_ISLNK(m)) return 'l';
    if (S_ISBLK(m)) return 'b';
    if (S_ISCHR(m)) return 'c';
    if (S_ISFIFO(m)) return 'p';
    if (S_ISSOCK(m)) return 's';
    return '\0';
}

static int read_symlink_target(int dfd, const char *name, const char *full_path,
                               off_t st_size, char **out, size_t *out_len) {
    size_t cap = (st_size > 0 && st_size < 65536) ? (size_t)st_size + 1 : 4096;
    for (;;) {
        char *buf = malloc(cap);
        if (!buf) return fail(full_path, strerror(errno));
        ssize_t n = readlinkat(dfd, name, buf, cap);
        if (n < 0) { int err = errno; free(buf); return fail(full_path, strerror(err)); }
        if ((size_t)n < cap) { *out = buf; *out_len = (size_t)n; return 0; }
        free(buf);
        if (cap >= (1u << 20)) return fail(full_path, "symlink target exceeds 1 MiB");
        cap *= 2;
    }
}

static int append_meta_line(Buf *meta, char y, mode_t mode, const char *path,
                            size_t path_len, const char *target, size_t target_len) {
    char hdr[32];
    int hlen = snprintf(hdr, sizeof(hdr), "%c %o ", y, (unsigned)(mode & 07777));
    if (hlen < 0) return -1;
    if (path_len > SIZE_MAX - (size_t)hlen - 5 || target_len > SIZE_MAX - (size_t)hlen - path_len - 5) {
        errno = ENOMEM;
        return -1;
    }
    if (buf_reserve(meta, (size_t)hlen + path_len + 4 + target_len + 1) != 0) return -1;
    memcpy(meta->ptr + meta->len, hdr, (size_t)hlen); meta->len += (size_t)hlen;
    memcpy(meta->ptr + meta->len, path, path_len); meta->len += path_len;
    memcpy(meta->ptr + meta->len, " -> ", 4); meta->len += 4;
    if (target_len > 0) { memcpy(meta->ptr + meta->len, target, target_len); meta->len += target_len; }
    meta->ptr[meta->len++] = '\n';
    return 0;
}

static int add_file_path(WalkAcc *acc, const char *path, size_t len) {
    if (acc->nfiles == acc->fcap) {
        size_t ncap = acc->fcap ? acc->fcap * 2 : 64;
        size_t *np = realloc(acc->foffs, ncap * sizeof(*np));
        if (!np) return -1;
        acc->foffs = np;
        acc->fcap = ncap;
    }
    size_t off = acc->fnames.len;
    if (buf_append(&acc->fnames, path, len + 1) != 0) return -1;
    acc->foffs[acc->nfiles++] = off;
    return 0;
}

static char *join_path(const char *dir, size_t dir_len, const char *name,
                       size_t name_len, size_t *out_len) {
    int has_slash = (dir_len > 0 && dir[dir_len - 1] == '/');
    size_t total = dir_len + (has_slash ? 0 : 1) + name_len;
    char *p = malloc(total + 1);
    if (!p) return NULL;
    memcpy(p, dir, dir_len);
    size_t pos = dir_len;
    if (!has_slash) p[pos++] = '/';
    memcpy(p + pos, name, name_len);
    p[total] = '\0';
    *out_len = total;
    return p;
}

// Takes ownership of dfd and closes it on every path.
static int walk_dir(WalkAcc *acc, int dfd, const char *dir_path, size_t dir_len, unsigned depth) {
    if (depth > MAX_DEPTH) {
        close(dfd);
        return fail(dir_path, "maximum directory depth exceeded");
    }
    DIR *dir = fdopendir(dfd);
    if (!dir) { int err = errno; close(dfd); return fail(dir_path, strerror(err)); }

    Subdir *subs = NULL;
    size_t nsubs = 0, subcap = 0;
    int rc = 0;

    for (;;) {
        errno = 0;
        struct dirent *ent = readdir(dir);
        if (!ent) {
            if (errno != 0) rc = fail(dir_path, strerror(errno));
            break;
        }
        const char *name = ent->d_name;
        if (name[0] == '.' && (name[1] == '\0' || (name[1] == '.' && name[2] == '\0'))) continue;

        size_t name_len = strlen(name), full_len = 0;
        char *full = join_path(dir_path, dir_len, name, name_len, &full_len);
        if (!full) { rc = fail(dir_path, strerror(errno)); break; }

        struct stat st;
        if (fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            rc = fail(full, strerror(errno)); free(full); break;
        }
        char y = mode_type_char(st.st_mode);
        if (y == '\0') { rc = fail(full, "unknown file type"); free(full); break; }

        char *target = NULL;
        size_t target_len = 0;
        if (y == 'l' && read_symlink_target(dfd, name, full, st.st_size, &target, &target_len) != 0) {
            free(full); rc = -1; break;
        }
        if (append_meta_line(&acc->meta, y, st.st_mode, full, full_len, target, target_len) != 0) {
            free(target); rc = fail(full, strerror(errno)); free(full); break;
        }
        free(target);

        if (y == 'f') {
            if (add_file_path(acc, full, full_len) != 0) rc = fail(full, strerror(errno));
            free(full);
            if (rc != 0) break;
        } else if (y == 'd') {
            if (nsubs == subcap) {
                size_t ncap = subcap ? subcap * 2 : 16;
                Subdir *ns = realloc(subs, ncap * sizeof(*ns));
                if (!ns) { rc = fail(full, strerror(errno)); free(full); break; }
                subs = ns;
                subcap = ncap;
            }
            subs[nsubs++] = (Subdir){.full = full, .full_len = full_len, .name_len = name_len};
        } else {
            free(full);
        }
    }

    for (size_t i = 0; i < nsubs; i++) {
        if (rc == 0) {
            const char *sname = subs[i].full + subs[i].full_len - subs[i].name_len;
            int cdfd = openat(dfd, sname, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (cdfd < 0) {
                rc = fail(subs[i].full, strerror(errno));
            } else {
                // Close parent dir before descending into its last child so linear chains hold O(1) fds.
                if (i + 1 == nsubs) {
                    int cerr = closedir(dir);
                    dir = NULL;
                    if (cerr != 0) { rc = fail(dir_path, strerror(errno)); close(cdfd); }
                }
                if (rc == 0 && walk_dir(acc, cdfd, subs[i].full, subs[i].full_len, depth + 1) != 0) {
                    rc = -1;
                }
            }
        }
        free(subs[i].full);
    }
    if (dir != NULL && closedir(dir) != 0 && rc == 0) rc = fail(dir_path, strerror(errno));
    free(subs);
    return rc;
}

static int cmp_slice(const void *a, const void *b) {
    const Slice *sa = a, *sb = b;
    size_t min = sa->len < sb->len ? sa->len : sb->len;
    int c = memcmp(sa->p, sb->p, min);
    return c != 0 ? c : (sa->len > sb->len) - (sa->len < sb->len);
}

static int cmp_strptr(const void *a, const void *b) {
    return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static int stage_update(Stage *s, const void *data, size_t len) {
    if (len == 0) return 0;
    if (len > STAGE_BUF_SIZE - s->len) {
        if (s->len > 0) {
            if (EVP_DigestUpdate(s->ctx, s->buf, s->len) != 1) return -1;
            s->len = 0;
        }
        if (len >= STAGE_BUF_SIZE) return EVP_DigestUpdate(s->ctx, data, len) == 1 ? 0 : -1;
    }
    memcpy(s->buf + s->len, data, len);
    s->len += len;
    return 0;
}

static int stage_flush(Stage *s) {
    if (s->len == 0) return 0;
    int ok = EVP_DigestUpdate(s->ctx, s->buf, s->len) == 1;
    s->len = 0;
    return ok ? 0 : -1;
}

static int walk_store_path(StorePath *sp, const EVP_MD *md) {
    struct stat st;
    if (fstatat(AT_FDCWD, sp->path, &st, AT_SYMLINK_NOFOLLOW) != 0) return fail(sp->path, strerror(errno));
    char y = mode_type_char(st.st_mode);
    if (y == '\0') return fail(sp->path, "unknown file type");

    WalkAcc acc = {0};
    size_t path_len = strlen(sp->path);
    char *target = NULL;
    size_t target_len = 0;
    if (y == 'l' && read_symlink_target(AT_FDCWD, sp->path, sp->path, st.st_size, &target, &target_len) != 0) {
        return -1;
    }
    if (append_meta_line(&acc.meta, y, st.st_mode, sp->path, path_len, target, target_len) != 0) {
        free(target); fail(sp->path, strerror(errno)); goto err;
    }
    free(target);

    if (y == 'f') {
        if (add_file_path(&acc, sp->path, path_len) != 0) { fail(sp->path, strerror(errno)); goto err; }
    } else if (y == 'd') {
        int dfd = openat(AT_FDCWD, sp->path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (dfd < 0) { fail(sp->path, strerror(errno)); goto err; }
        if (walk_dir(&acc, dfd, sp->path, path_len, 0) != 0) goto err;
    }

    // Split part (a) on '\n' (including any '\n' inside names/targets) to match `LC_ALL=C sort`.
    size_t nlines = 0;
    for (size_t i = 0; i < acc.meta.len; i++) {
        if (acc.meta.ptr[i] == '\n') nlines++;
    }
    Slice *slices = nlines > 0 ? malloc(nlines * sizeof(*slices)) : NULL;
    if (!slices && nlines > 0) { fail(sp->path, strerror(errno)); goto err; }
    for (size_t i = 0, sidx = 0, start = 0; i < acc.meta.len; i++) {
        if (acc.meta.ptr[i] == '\n') {
            slices[sidx++] = (Slice){.p = acc.meta.ptr + start, .len = i - start};
            start = i + 1;
        }
    }
    if (nlines > 1) qsort(slices, nlines, sizeof(*slices), cmp_slice);

    sp->outer_ctx = EVP_MD_CTX_new();
    if (!sp->outer_ctx || EVP_DigestInit_ex(sp->outer_ctx, md, NULL) != 1) {
        free(slices); fail(sp->path, "EVP_DigestInit_ex failed"); goto err;
    }

    Stage stg = {.ctx = sp->outer_ctx};
    for (size_t i = 0; i < nlines; i++) {
        if (stage_update(&stg, slices[i].p, slices[i].len) != 0 || stage_update(&stg, "\n", 1) != 0) {
            free(slices); fail(sp->path, "EVP_DigestUpdate failed"); goto err;
        }
    }
    free(slices);
    free(acc.meta.ptr);
    acc.meta.ptr = NULL;
    if (stage_flush(&stg) != 0) { fail(sp->path, "EVP_DigestUpdate failed"); goto err; }

    sp->nfiles = acc.nfiles;
    if (acc.nfiles == 0) {
        free(acc.fnames.ptr);
        free(acc.foffs);
        unsigned int dlen = 0;
        if (EVP_DigestFinal_ex(sp->outer_ctx, sp->digest, &dlen) != 1) {
            fail(sp->path, "EVP_DigestFinal_ex failed"); goto err;
        }
        EVP_MD_CTX_free(sp->outer_ctx);
        sp->outer_ctx = NULL;
        return 0;
    }

    sp->fnames_buf = acc.fnames.ptr;
    sp->files = malloc(acc.nfiles * sizeof(*sp->files));
    sp->file_digests = malloc(acc.nfiles * sizeof(*sp->file_digests));
    if (!sp->files || !sp->file_digests) {
        free(acc.foffs); fail(sp->path, strerror(errno)); goto err_ctx;
    }
    for (size_t i = 0; i < acc.nfiles; i++) sp->files[i] = sp->fnames_buf + acc.foffs[i];
    free(acc.foffs);
    if (acc.nfiles > 1) qsort(sp->files, acc.nfiles, sizeof(*sp->files), cmp_strptr);
    return 0;

err:
    free(acc.meta.ptr);
    free(acc.fnames.ptr);
    free(acc.foffs);
err_ctx:
    if (sp->outer_ctx) { EVP_MD_CTX_free(sp->outer_ctx); sp->outer_ctx = NULL; }
    free(sp->files); free(sp->fnames_buf); free(sp->file_digests);
    sp->files = NULL; sp->fnames_buf = NULL; sp->file_digests = NULL;
    return -1;
}

static int hash_file(const char *path, uint8_t out_digest[32], EVP_MD_CTX *ctx,
                     const EVP_MD *md, char *io_buf, size_t io_buf_size) {
    // Phase 2 opens regular files by full path; paths > PATH_MAX fail closed (matches sha256sum).
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return fail(path, strerror(errno));
    struct stat st;
    int fst = fstat(fd, &st);
    if (fst != 0 || !S_ISREG(st.st_mode)) {
        int err = errno;
        close(fd);
        return fail(path, fst != 0 ? strerror(err) : "not a regular file");
    }
    (void)posix_fadvise(fd, 0, 0, POSIX_FADV_SEQUENTIAL);

    if (EVP_DigestInit_ex(ctx, md, NULL) != 1) { close(fd); return fail(path, "EVP_DigestInit_ex failed"); }
    for (;;) {
        ssize_t n = read(fd, io_buf, io_buf_size);
        if (n > 0) {
            if (EVP_DigestUpdate(ctx, io_buf, (size_t)n) != 1) {
                close(fd); return fail(path, "EVP_DigestUpdate failed");
            }
        } else if (n == 0) {
            break;
        } else if (errno != EINTR) {
            int err = errno; close(fd); return fail(path, strerror(err));
        }
    }
    if (close(fd) != 0) return fail(path, strerror(errno));
    unsigned int dlen = 0;
    if (EVP_DigestFinal_ex(ctx, out_digest, &dlen) != 1) return fail(path, "EVP_DigestFinal_ex failed");
    return 0;
}

static void to_hex(const uint8_t d[32], char hex[64]) {
    static const char tbl[] = "0123456789abcdef";
    for (int i = 0; i < 32; i++) {
        hex[i * 2] = tbl[(d[i] >> 4) & 0xf];
        hex[i * 2 + 1] = tbl[d[i] & 0xf];
    }
}

static int needs_sha256sum_escape(const char *s) {
    for (; *s; s++) {
        if (*s == '\\' || *s == '\n' || *s == '\r') return 1;
    }
    return 0;
}

static int finalize_store_path(StorePath *sp) {
    Stage stg = {.ctx = sp->outer_ctx};
    int rc = 0;

    for (size_t i = 0; i < sp->nfiles && rc == 0; i++) {
        char hex[64];
        to_hex(sp->file_digests[i], hex);
        const char *p = sp->files[i];
        int esc = needs_sha256sum_escape(p);
        if ((esc && stage_update(&stg, "\\", 1) != 0) ||
            stage_update(&stg, hex, 64) != 0 ||
            stage_update(&stg, "  ", 2) != 0) {
            rc = -1;
            break;
        }
        if (!esc) {
            if (stage_update(&stg, p, strlen(p)) != 0) rc = -1;
        } else {
            for (const char *c = p; *c && rc == 0; c++) {
                const char *rep = (*c == '\\') ? "\\\\" : (*c == '\n') ? "\\n" : (*c == '\r') ? "\\r" : c;
                if (stage_update(&stg, rep, rep == c ? 1 : 2) != 0) rc = -1;
            }
        }
        if (rc == 0 && stage_update(&stg, "\n", 1) != 0) rc = -1;
    }

    unsigned int dlen = 0;
    if (rc != 0 || stage_flush(&stg) != 0 || EVP_DigestFinal_ex(sp->outer_ctx, sp->digest, &dlen) != 1) {
        rc = fail(sp->path, "outer SHA-256 finalization failed");
    }

    EVP_MD_CTX_free(sp->outer_ctx);
    sp->outer_ctx = NULL;
    free(sp->files); free(sp->fnames_buf); free(sp->file_digests);
    sp->files = NULL; sp->fnames_buf = NULL; sp->file_digests = NULL;
    return rc;
}

static void *walk_worker(void *arg) {
    WorkState *ws = arg;
    for (;;) {
        if (atomic_load_explicit(&ws->had_error, memory_order_relaxed)) break;
        size_t idx = atomic_fetch_add_explicit(&ws->next_idx, 1, memory_order_relaxed);
        if (idx >= ws->npaths) break;
        if (walk_store_path(&ws->paths[idx], ws->md) != 0) {
            atomic_store(&ws->had_error, 1);
            break;
        }
    }
    return NULL;
}

static void *hash_worker(void *arg) {
    WorkState *ws = arg;
    char *io_buf = malloc(IO_BUF_SIZE);
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if (!io_buf || !ctx) {
        free(io_buf); EVP_MD_CTX_free(ctx);
        fail("worker init", strerror(errno));
        atomic_store(&ws->had_error, 1);
        return NULL;
    }
    for (;;) {
        if (atomic_load_explicit(&ws->had_error, memory_order_relaxed)) break;
        size_t idx = atomic_fetch_add_explicit(&ws->next_idx, 1, memory_order_relaxed);
        if (idx >= ws->ntasks) break;
        if (hash_file(ws->tasks[idx].path, ws->tasks[idx].digest, ctx, ws->md, io_buf, IO_BUF_SIZE) != 0) {
            atomic_store(&ws->had_error, 1);
            break;
        }
    }
    EVP_MD_CTX_free(ctx);
    free(io_buf);
    return NULL;
}

static void run_phase(WorkState *ws, size_t nthreads, void *(*fn)(void *)) {
    atomic_store(&ws->next_idx, 0);
    pthread_t *tids = calloc(nthreads, sizeof(*tids));
    if (!tids) { fail("init", strerror(errno)); atomic_store(&ws->had_error, 1); return; }
    size_t created = 0;
    for (size_t i = 0; i < nthreads; i++) {
        int err = pthread_create(&tids[i], NULL, fn, ws);
        if (err != 0) { fail("pthread_create", strerror(err)); atomic_store(&ws->had_error, 1); break; }
        created++;
    }
    for (size_t i = 0; i < created; i++) {
        int err = pthread_join(tids[i], NULL);
        if (err != 0) { fail("pthread_join", strerror(err)); atomic_store(&ws->had_error, 1); }
    }
    free(tids);
}

static int cmp_store_path(const void *a, const void *b) {
    return strcmp(((const StorePath *)a)->path, ((const StorePath *)b)->path);
}

static void free_paths(StorePath *paths, size_t npaths) {
    for (size_t i = 0; i < npaths; i++) {
        if (paths[i].outer_ctx) EVP_MD_CTX_free(paths[i].outer_ctx);
        free(paths[i].files); free(paths[i].fnames_buf); free(paths[i].file_digests);
        free(paths[i].path);
    }
    free(paths);
}

int main(void) {
    // Allow deep branching walks without hitting a 1024-fd soft limit.
    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl) == 0) {
        rlim_t want = 65536;
        if (rl.rlim_max != RLIM_INFINITY && want > rl.rlim_max) want = rl.rlim_max;
        if (rl.rlim_cur < want) { rl.rlim_cur = want; (void)setrlimit(RLIMIT_NOFILE, &rl); }
    }

    StorePath *paths = NULL;
    size_t npaths = 0, pcap = 0;
    char *line = NULL;
    size_t lcap = 0;
    ssize_t llen;
    while ((llen = getline(&line, &lcap, stdin)) != -1) {
        if (llen > 0 && line[llen - 1] == '\n') line[--llen] = '\0';
        if (llen == 0) continue;
        if (npaths == pcap) {
            size_t ncap = pcap ? pcap * 2 : 256;
            StorePath *np = realloc(paths, ncap * sizeof(*np));
            if (!np) { fail("stdin", strerror(errno)); free(line); free_paths(paths, npaths); return 1; }
            paths = np;
            pcap = ncap;
        }
        memset(&paths[npaths], 0, sizeof(StorePath));
        if (!(paths[npaths].path = strdup(line))) {
            fail("stdin", strerror(errno)); free(line); free_paths(paths, npaths); return 1;
        }
        npaths++;
    }
    if (ferror(stdin)) { fail("stdin", strerror(errno)); free(line); free_paths(paths, npaths); return 1; }
    free(line);

    if (npaths == 0) {
        free(paths);
        if (fflush(stdout) != 0 || ferror(stdout) || fclose(stdout) != 0) {
            fail("stdout", strerror(errno)); return 1;
        }
        return 0;
    }

    EVP_MD *md = EVP_MD_fetch(NULL, "SHA256", NULL);
    if (!md) { fail("OpenSSL", "EVP_MD_fetch(SHA256) failed"); free_paths(paths, npaths); return 1; }

    long nprocs = sysconf(_SC_NPROCESSORS_ONLN);
    size_t nthreads = (nprocs > 0) ? (size_t)nprocs : 1;
    WorkState ws = {.paths = paths, .npaths = npaths, .md = md};

    run_phase(&ws, npaths < nthreads ? npaths : nthreads, walk_worker);

    FileTask *tasks = NULL;
    if (!atomic_load(&ws.had_error)) {
        size_t total_files = 0;
        for (size_t i = 0; i < npaths; i++) {
            if (paths[i].nfiles > SIZE_MAX - total_files) {
                fail("init", strerror(ENOMEM)); atomic_store(&ws.had_error, 1); break;
            }
            total_files += paths[i].nfiles;
        }
        if (!atomic_load(&ws.had_error) && total_files > 0) {
            if (!(tasks = malloc(total_files * sizeof(*tasks)))) {
                fail("init", strerror(errno)); atomic_store(&ws.had_error, 1);
            } else {
                size_t k = 0;
                for (size_t i = 0; i < npaths; i++) {
                    for (size_t j = 0; j < paths[i].nfiles; j++) {
                        tasks[k++] = (FileTask){.path = paths[i].files[j], .digest = paths[i].file_digests[j]};
                    }
                }
                ws.tasks = tasks;
                ws.ntasks = total_files;
                run_phase(&ws, total_files < nthreads ? total_files : nthreads, hash_worker);
            }
        }
    }
    free(tasks);

    int rc = atomic_load(&ws.had_error) ? 1 : 0;
    for (size_t i = 0; i < npaths && rc == 0; i++) {
        if (paths[i].nfiles > 0 && finalize_store_path(&paths[i]) != 0) rc = 1;
    }
    if (rc == 0) {
        if (npaths > 1) qsort(paths, npaths, sizeof(*paths), cmp_store_path);
        for (size_t i = 0; i < npaths; i++) {
            char hex[65];
            to_hex(paths[i].digest, hex);
            hex[64] = '\0';
            if (printf("%s %s\n", hex, paths[i].path) < 0) { fail("stdout", strerror(errno)); rc = 1; break; }
        }
        if (rc == 0 && (fflush(stdout) != 0 || ferror(stdout) || fclose(stdout) != 0)) {
            fail("stdout", strerror(errno)); rc = 1;
        }
    }

    EVP_MD_free(md);
    free_paths(paths, npaths);
    return rc;
}
