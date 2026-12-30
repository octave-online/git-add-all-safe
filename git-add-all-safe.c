#define _POSIX_C_SOURCE 200809L
#include <git2.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

static git_repository *repo;
static git_index *index_out, *index_old;
static git_odb *odb;
static int filemode = 1;

static int fail(const char *what)
{
	const git_error *error = git_error_last();
	fprintf(stderr, "git-add-all-safe: %s: %s\n", what,
		error ? error->message : strerror(errno));
	return -1;
}

static const git_index_entry *old_entry(const char *path)
{
	const git_index_entry *entry;
	int stage;
	for (stage = 0; stage <= 3; stage++)
		if ((entry = git_index_get_bypath(index_old, path, stage)))
			return entry;
	return NULL;
}

static int has_tracked_child(const char *path)
{
	size_t i, n = strlen(path);
	for (i = 0; i < git_index_entrycount(index_old); i++) {
		const git_index_entry *entry = git_index_get_byindex(index_old, i);
		if (!strncmp(entry->path, path, n) && entry->path[n] == '/')
			return 1;
	}
	return 0;
}

static int add_file(int dir, const char *name, const char *path,
		    const struct stat *before)
{
	git_index_entry entry = {0};
	const git_index_entry *old = old_entry(path);
	git_odb_stream *stream = NULL;
	struct stat st;
	int fd = -1, result = -1;
	char buf[65536];
	ssize_t n;

	entry.path = path;
	if (S_ISLNK(before->st_mode)) {
		size_t size = before->st_size > 0 ? (size_t)before->st_size + 1 : 256;
		char *target = NULL;
		for (;;) {
			char *next = realloc(target, size);
			if (!next) { free(target); return fail("allocate symlink"); }
			target = next;
			n = readlinkat(dir, name, target, size);
			if (n < 0) { free(target); return fail(path); }
			if ((size_t)n < size) break;
			if (size > SIZE_MAX / 2) { free(target); errno = EOVERFLOW; return fail(path); }
			size *= 2;
		}
		if (git_odb_write(&entry.id, odb, target, (size_t)n, GIT_OBJECT_BLOB) < 0) {
			free(target);
			return fail(path);
		}
		free(target);
		entry.mode = GIT_FILEMODE_LINK;
	} else {
		fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
		if (fd < 0) return fail(path);
		if (fstat(fd, &st) < 0) { fail(path); goto done; }
		if (!S_ISREG(st.st_mode) || st.st_dev != before->st_dev ||
		    st.st_ino != before->st_ino || st.st_size < 0) {
			errno = EINVAL; fail(path); goto done;
		}
		if (git_odb_open_wstream(&stream, odb, (git_object_size_t)st.st_size,
					 GIT_OBJECT_BLOB) < 0) { fail(path); goto done; }
		while ((n = read(fd, buf, sizeof(buf))) > 0)
			if (git_odb_stream_write(stream, buf, (size_t)n) < 0) {
				fail(path); goto done;
			}
		if (n < 0) { fail(path); goto done; }
		if (git_odb_stream_finalize_write(&entry.id, stream) < 0) {
			fail(path); goto done;
		}
		entry.mode = (st.st_mode & 0111) ? GIT_FILEMODE_BLOB_EXECUTABLE : GIT_FILEMODE_BLOB;
		if (!filemode && old && (old->mode == GIT_FILEMODE_BLOB ||
					 old->mode == GIT_FILEMODE_BLOB_EXECUTABLE))
			entry.mode = old->mode;
	}
	if (git_index_add(index_out, &entry) < 0) { fail(path); goto done; }
	result = 0;
done:
	git_odb_stream_free(stream);
	if (fd >= 0) close(fd);
	return result;
}

static int scan_dir(int fd, const char *prefix)
{
	DIR *dir = fdopendir(fd);
	struct dirent *item;
	int result = -1;
	if (!dir) { close(fd); return fail(prefix); }
	for (;;) {
		struct stat st;
		char *path;
		size_t len;
		int ignored = 0, child;
		errno = 0;
		item = readdir(dir);
		if (!item) {
			if (errno) fail(prefix);
			else result = 0;
			break;
		}
		if (!strcmp(item->d_name, ".") || !strcmp(item->d_name, "..") ||
		    !strcasecmp(item->d_name, ".git"))
			continue;
		len = strlen(prefix) + strlen(item->d_name) + 2;
		path = malloc(len);
		if (!path) { fail("allocate path"); break; }
		snprintf(path, len, "%s%s%s", prefix, *prefix ? "/" : "", item->d_name);
		if (fstatat(dirfd(dir), item->d_name, &st, AT_SYMLINK_NOFOLLOW) < 0) {
			fail(path); free(path); break;
		}
		if (S_ISDIR(st.st_mode)) {
			child = openat(dirfd(dir), item->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
			if (child < 0) { fail(path); free(path); break; }
			if (fstatat(child, ".git", &st, AT_SYMLINK_NOFOLLOW) == 0) {
				close(child); free(path); continue;
			}
			if (errno != ENOENT) { fail(path); close(child); free(path); break; }
			if (git_ignore_path_is_ignored(&ignored, repo, path) < 0) {
				fail(path); close(child); free(path); break;
			}
			if (ignored && !has_tracked_child(path)) {
				close(child); free(path); continue;
			}
			if (scan_dir(child, path) < 0) { free(path); break; }
		} else if (S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) {
			if (!old_entry(path) && git_ignore_path_is_ignored(&ignored, repo, path) < 0) {
				fail(path); free(path); break;
			}
			if (!ignored && add_file(dirfd(dir), item->d_name, path, &st) < 0) {
				free(path); break;
			}
		}
		free(path);
	}
	closedir(dir);
	return result;
}

int main(int argc, char **argv)
{
	git_config *config = NULL;
	const char *workdir, *index_path;
	int fd, config_result, result = 1;
	(void)argv;
	if (argc != 1) {
		fprintf(stderr, "usage: git-add-all-safe\n");
		return 2;
	}
	if (git_libgit2_init() < 0) return 1;
	if (git_repository_open_ext(&repo, ".", 0, NULL) < 0) { fail("open repository"); goto done; }
	workdir = git_repository_workdir(repo);
	if (!workdir) { fprintf(stderr, "git-add-all-safe: bare repository\n"); goto done; }
	if (git_repository_index(&index_out, repo) < 0) { fail("open index"); goto done; }
	index_path = git_index_path(index_out);
	if (!index_path || git_index_open(&index_old, index_path) < 0) { fail("read index"); goto done; }
	if (git_repository_odb(&odb, repo) < 0) { fail("open object database"); goto done; }
	if (git_repository_config(&config, repo) < 0) { fail("open config"); goto done; }
	config_result = git_config_get_bool(&filemode, config, "core.filemode");
	if (config_result == GIT_ENOTFOUND)
		filemode = 1;
	else if (config_result < 0) { fail("read core.filemode"); goto done; }
	git_error_clear();
	if (git_index_clear(index_out) < 0) { fail("clear index"); goto done; }
	fd = open(workdir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
	if (fd < 0) { fail("open worktree"); goto done; }
	if (scan_dir(fd, "") < 0) goto done;
	if (git_index_write(index_out) < 0) { fail("write index"); goto done; }
	result = 0;
done:
	git_config_free(config);
	git_odb_free(odb);
	git_index_free(index_old);
	git_index_free(index_out);
	git_repository_free(repo);
	git_libgit2_shutdown();
	return result;
}
