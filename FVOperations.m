/*
 * This file is part of Workspace.
 * Copyright (C) 2026 FileViewer contributors
 *
 * Workspace is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 3,
 * as published by the Free Software Foundation.
 *
 * Workspace is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with Workspace. If not, see <https://www.gnu.org/licenses/>.
 *
 * SPDX-License-Identifier: GPL-3.0-only
 */

#define _GNU_SOURCE 1
#import "FVOperations.h"
#include <sys/stat.h>
#include <sys/syscall.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <fts.h>
#include <errno.h>
#include <time.h>

unsigned long long
FVTreeSize (NSString *path, unsigned long long *entries, volatile BOOL *stop)
{
  unsigned long long total = 0, count = 0;
  char *roots[2] = { (char *)[path fileSystemRepresentation], NULL };
  FTS *tree = fts_open (roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
  if (tree)
    {
      FTSENT *entry;
      while ((!stop || !*stop) && (entry = fts_read (tree)))
        {
          if (entry->fts_info == FTS_DP)
            continue;
          count++;
          if (entry->fts_info == FTS_F && entry->fts_statp)
            total += entry->fts_statp->st_size;
        }
      fts_close (tree);
    }
  if (entries)
    *entries = count;
  return total;
}

static BOOL
FVError (NSError **error, NSString *message)
{
  if (error)
    *error =
        [NSError errorWithDomain:NSLocalizedString(@"Workspace", nil)
                            code:errno
                        userInfo:[NSDictionary dictionaryWithObject:message
                                                             forKey:NSLocalizedDescriptionKey]];
  return NO;
}

static BOOL
FVRepresentablePath (NSString *path)
{
  if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath])
    return NO;
  const char *bytes = [path fileSystemRepresentation];
  if (!bytes)
    return NO;
  NSString *roundtrip =
      [[NSFileManager defaultManager] stringWithFileSystemRepresentation:bytes
                                                                  length:strlen (bytes)];
  return [roundtrip isEqual:path];
}

static BOOL
FVExists (NSString *p)
{
  struct stat st;
  return lstat ([p fileSystemRepresentation], &st) == 0;
}

/* Fail closed on platforms without atomic no-replace rename. */
static int
FVRename (NSString *a, NSString *b)
{
#if defined(__FreeBSD__) && defined(RENAME_NOREPLACE)
  const char *from = [a fileSystemRepresentation], *to = [b fileSystemRepresentation];
  struct stat st;
  /* FreeBSD 15's renameat2 (NextBSD). */
  if (renameat2 (AT_FDCWD, from, AT_FDCWD, to, RENAME_NOREPLACE) == 0)
    return 0;
  if (errno != EOPNOTSUPP && errno != ENOTSUP)
    return -1;
  /* A filesystem without it (NFS, so every network home): a file or link
     by linkat and unlink, which never replaces; a folder by rename after
     checking the name is free (rename never replaces a folder that has
     anything in it). */
  if (lstat (from, &st))
    return -1;
  if (!S_ISDIR (st.st_mode))
    {
      if (linkat (AT_FDCWD, from, AT_FDCWD, to, 0))
        return -1;
      unlink (from);
      return 0;
    }
  if (lstat (to, &st) == 0)
    {
      errno = EEXIST;
      return -1;
    }
  return rename (from, to);
#elif defined(SYS_renameat2)
  return syscall (SYS_renameat2, AT_FDCWD, [a fileSystemRepresentation], AT_FDCWD,
                  [b fileSystemRepresentation], 1 /* RENAME_NOREPLACE */);
#else
  errno = ENOTSUP;
  return -1;
#endif
}

static NSString *
FVUnique (NSString *folder, NSString *prefix)
{
  return
      [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", prefix,
                                                                        [[NSProcessInfo processInfo]
                                                                            globallyUniqueString]]];
}

/* The same entry reached through its own folder, possibly by a symlinked path.
   Hard-link aliases elsewhere are not the same entry. */
static BOOL
FVSameEntry (NSString *a, NSString *b)
{
  struct stat x, y;
  if (lstat ([a fileSystemRepresentation], &x) || lstat ([b fileSystemRepresentation], &y))
    return NO;
  return x.st_dev == y.st_dev && x.st_ino == y.st_ino
         && [[a lastPathComponent] isEqual:[b lastPathComponent]]
         && [[[a stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath]
             isEqual:[[b stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath]];
}

/* Finder's copy names: "notes copy.txt", then "notes copy 2.txt". */
static NSString *
FVCopyName (NSString *folder, NSString *name)
{
  NSString *extension = [name pathExtension];
  NSString *base = [name stringByDeletingPathExtension];
  if (![extension length] || ![base length] || [extension rangeOfString:@" "].location != NSNotFound)
    {
      extension = @"";
      base = name;
    }
  NSUInteger n = 1;
  NSString *dest;
  do
    {
      NSString *copy = n == 1 ? [base stringByAppendingString:NSLocalizedString(@" copy", nil)]
                              : [base stringByAppendingFormat:NSLocalizedString(@" copy %lu", nil), (unsigned long)n];
      if ([extension length])
        copy = [copy stringByAppendingPathExtension:extension];
      dest = [folder stringByAppendingPathComponent:copy];
      n++;
    }
  while (FVExists (dest));
  return dest;
}

/* Rewind's Keep Both names: "notes (restored).txt", then
   "notes (restored 2).txt". */
static NSString *
FVRestoredName (NSString *folder, NSString *name)
{
  NSString *extension = [name pathExtension];
  NSString *base = [name stringByDeletingPathExtension];
  if (![extension length] || ![base length] || [extension rangeOfString:@" "].location != NSNotFound)
    {
      extension = @"";
      base = name;
    }
  NSUInteger n = 1;
  NSString *dest;
  do
    {
      NSString *restored = n == 1 ? [base stringByAppendingString:NSLocalizedString(@" (restored)", nil)]
                                  : [base stringByAppendingFormat:NSLocalizedString(@" (restored %lu)", nil),
                                                                  (unsigned long)n];
      if ([extension length])
        restored = [restored stringByAppendingPathExtension:extension];
      dest = [folder stringByAppendingPathComponent:restored];
      n++;
    }
  while (FVExists (dest));
  return dest;
}

/* A failed item: the path it concerns and a reason without that path. */
static NSDictionary *
FVFailure (NSString *path, NSString *reason)
{
  NSString *prefix = [path stringByAppendingString:@": "];
  if ([reason hasPrefix:prefix])
    reason = [reason substringFromIndex:[prefix length]];
  return [NSDictionary dictionaryWithObjectsAndKeys:path, @"path", reason, @"reason", nil];
}

static BOOL
FVSameStat (struct stat a, struct stat b)
{
  return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
         && a.st_mtim.tv_sec == b.st_mtim.tv_sec && a.st_mtim.tv_nsec == b.st_mtim.tv_nsec
         && a.st_ctim.tv_sec == b.st_ctim.tv_sec && a.st_ctim.tv_nsec == b.st_ctim.tv_nsec;
}

/* Open the folder holding a top-level item. Everything below it is reached
   relative to an already-open descriptor, never by pathname again. */
static int
FVOpenParent (NSString *path)
{
  return open ([[path stringByDeletingLastPathComponent] fileSystemRepresentation],
               O_RDONLY | O_DIRECTORY | O_CLOEXEC);
}

static NSString *
FVEntryName (const char *bytes)
{
  NSString *name =
      [[NSFileManager defaultManager] stringWithFileSystemRepresentation:bytes
                                                                  length:strlen (bytes)];
  if (!name || strcmp ([name fileSystemRepresentation], bytes))
    return nil;
  return name;
}

/* Recursive copier never follows a source link. Every destination is exclusive.
   The staging directory is private. Special files are rejected, not opened.
   Each entry is named relative to its opened parent (openat/fstatat with
   O_NOFOLLOW/AT_SYMLINK_NOFOLLOW), so a folder renamed or replaced during the
   copy cannot redirect it. src and dst are only used in messages. */
static BOOL
FVCopyAt (int srcDir, const char *s, NSString *src, int dstDir, const char *d, NSString *dst,
          FVOperations *job, NSMutableDictionary *manifest, NSMutableSet *ancestors,
          NSString *relative, NSError **error)
{
  if ([job cancelled])
    return FVError (error, NSLocalizedString(@"Cancelled; source retained.", nil));
  [job copyingEntry:src];
  struct stat before, after;
  if (fstatat (srcDir, s, &before, AT_SYMLINK_NOFOLLOW))
    return FVError (error, [NSString stringWithFormat:@"%@: %s", src, strerror (errno)]);
  if (S_ISLNK (before.st_mode))
    {
      size_t capacity = before.st_size + 4096;
      char *buffer = malloc (capacity);
      ssize_t size = readlinkat (srcDir, s, buffer, capacity - 1);
      if (size < 0 || (size_t)size >= capacity - 1)
        {
          free (buffer);
          return FVError (error, NSLocalizedString(@"Cannot read complete symbolic link", nil));
        }
      buffer[size] = 0;
      int result = symlinkat (buffer, dstDir, d);
      free (buffer);
      if (result)
        return FVError (error,
                        [NSString stringWithFormat:NSLocalizedString(@"Cannot copy link: %s", nil), strerror (errno)]);
    }
  else if (S_ISREG (before.st_mode))
    {
      int input = openat (srcDir, s, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
      if (input < 0)
        return FVError (error,
                        [NSString stringWithFormat:NSLocalizedString(@"Cannot read %@: %s", nil), src, strerror (errno)]);
      struct stat opened;
      if (fstat (input, &opened) || !FVSameStat (before, opened))
        {
          close (input);
          return FVError (error, NSLocalizedString(@"Source changed before opening", nil));
        }
      int output = openat (dstDir, d, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
      if (output < 0)
        {
          close (input);
          return FVError (
              error, [NSString stringWithFormat:NSLocalizedString(@"Cannot create %@: %s", nil), dst, strerror (errno)]);
        }
      char buffer[131072];
      ssize_t count;
      BOOL ok = YES;
      while ((count = read (input, buffer, sizeof (buffer))) != 0)
        {
          if (count < 0)
            {
              if (errno == EINTR)
                continue;
              ok = NO;
              break;
            }
          if ([job cancelled])
            {
              ok = NO;
              errno = ECANCELED;
              break;
            }
          ssize_t offset = 0;
          while (offset < count)
            {
              ssize_t wrote = write (output, buffer + offset, count - offset);
              if (wrote < 0 && errno == EINTR)
                continue;
              if (wrote <= 0)
                {
                  ok = NO;
                  break;
                }
              offset += wrote;
            }
          if (!ok)
            break;
          [job copiedBytes:count];
        }
      if (fstat (input, &after) || !FVSameStat (before, after))
        {
          ok = NO;
          errno = EBUSY;
        }
      struct timespec times[2] = { before.st_atim, before.st_mtim };
      if (ok
          && (fchmod (output, before.st_mode & 0777) || futimens (output, times) || fsync (output)))
        ok = NO;
      int saved = errno;
      close (input);
      if (close (output))
        {
          ok = NO;
          saved = errno;
        }
      errno = saved;
      if (!ok)
        return FVError (error,
                        [NSString stringWithFormat:NSLocalizedString(@"Copy of %@ incomplete: %s. Source retained.", nil),
                                                   src, strerror (errno)]);
    }
  else if (S_ISDIR (before.st_mode))
    {
      NSString *identity =
          [NSString stringWithFormat:@"%llu:%llu", (unsigned long long)before.st_dev,
                                     (unsigned long long)before.st_ino];
      if ([ancestors containsObject:identity])
        return FVError (error, NSLocalizedString(@"Recursive directory cycle detected; source retained", nil));
      [ancestors addObject:identity];
      int fd = openat (srcDir, s, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
      if (fd < 0)
        return FVError (error, [NSString stringWithFormat:NSLocalizedString(@"Cannot read directory %@: %s", nil), src,
                                                          strerror (errno)]);
      struct stat opened;
      if (fstat (fd, &opened) || !FVSameStat (before, opened))
        {
          close (fd);
          return FVError (error, NSLocalizedString(@"Directory changed before opening", nil));
        }
      DIR *dir = fdopendir (fd);
      if (!dir)
        {
          close (fd);
          return FVError (error, NSLocalizedString(@"Cannot enumerate directory", nil));
        }
      if (mkdirat (dstDir, d, 0700))
        {
          closedir (dir);
          return FVError (error, NSLocalizedString(@"Cannot create destination directory", nil));
        }
      int out = openat (dstDir, d, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
      if (out < 0)
        {
          closedir (dir);
          return FVError (error, NSLocalizedString(@"Cannot open destination directory", nil));
        }
      struct dirent *entry;
      BOOL ok = YES;
      errno = 0;
      while ((entry = readdir (dir)))
        {
          if (!strcmp (entry->d_name, ".") || !strcmp (entry->d_name, ".."))
            continue;
          NSString *name = FVEntryName (entry->d_name);
          if (!name)
            {
              ok = FVError (error, NSLocalizedString(@"Unrepresentable filename; source retained", nil));
              break;
            }
          if (!FVCopyAt (fd, entry->d_name, [src stringByAppendingPathComponent:name], out,
                         entry->d_name, [dst stringByAppendingPathComponent:name], job, manifest,
                         ancestors, [relative stringByAppendingPathComponent:name], error))
            {
              ok = NO;
              break;
            }
          errno = 0;
        }
      if (ok && errno)
        ok = FVError (error, NSLocalizedString(@"Directory enumeration failed", nil));
      if (ok && (fstat (fd, &after) || !FVSameStat (before, after)))
        ok = FVError (error, NSLocalizedString(@"Directory changed while copying; source retained", nil));
      closedir (dir);
      struct timespec times[2] = { before.st_atim, before.st_mtim };
      if (ok && (fchmod (out, before.st_mode & 0777) || futimens (out, times)))
        ok = FVError (error, NSLocalizedString(@"Cannot preserve directory metadata", nil));
      close (out);
      if (!ok)
        return NO;
    }
  else
    return FVError (error, NSLocalizedString(@"Sockets, devices and FIFOs are not copied", nil));
  if (fstatat (srcDir, s, &after, AT_SYMLINK_NOFOLLOW) || !FVSameStat (before, after))
    return FVError (error, NSLocalizedString(@"Source changed during copy; source retained", nil));
  if (S_ISDIR (before.st_mode))
    [ancestors
        removeObject:[NSString stringWithFormat:@"%llu:%llu", (unsigned long long)before.st_dev,
                                                (unsigned long long)before.st_ino]];
  [manifest setObject:[NSData dataWithBytes:&before length:sizeof (before)] forKey:relative];
  return YES;
}

static BOOL
FVCopy (NSString *src, NSString *dst, FVOperations *job, NSMutableDictionary *manifest,
        NSMutableSet *ancestors, NSString *relative, NSError **error)
{
  int srcDir = FVOpenParent (src);
  if (srcDir < 0)
    return FVError (error, [NSString stringWithFormat:@"%@: %s", src, strerror (errno)]);
  int dstDir = FVOpenParent (dst);
  if (dstDir < 0)
    {
      close (srcDir);
      return FVError (error, NSLocalizedString(@"Cannot open private staging directory", nil));
    }
  BOOL ok = FVCopyAt (srcDir, [[src lastPathComponent] fileSystemRepresentation], src, dstDir,
                      [[dst lastPathComponent] fileSystemRepresentation], dst, job, manifest,
                      ancestors, relative, error);
  close (srcDir);
  close (dstDir);
  return ok;
}

static BOOL
FVSnapshotMatchesStat (struct stat actual, NSDictionary *manifest, NSString *relative)
{
  NSData *record = [manifest objectForKey:relative];
  struct stat expected;
  if ([record length] != sizeof (expected))
    return NO;
  [record getBytes:&expected length:sizeof (expected)];
  if (![relative length])
    {
      expected.st_ctim = actual.st_ctim;
      /* UFS rewrites a moved folder's ".." entry, which also sets its mtime.
         Its entries are still checked one by one, and removal stops at any
         entry that is not in the manifest. */
      if (S_ISDIR (actual.st_mode))
        expected.st_mtim = actual.st_mtim;
    }
  return FVSameStat (expected, actual) && expected.st_mode == actual.st_mode;
}

/* Verify again after atomically detaching the source into a private directory.
   Only its root ctime (and, for a folder, mtime) changes because of that rename. */
static BOOL
FVSnapshotMatches (NSString *path, NSDictionary *manifest, NSString *relative)
{
  struct stat actual;
  if (lstat ([path fileSystemRepresentation], &actual))
    return NO;
  return FVSnapshotMatchesStat (actual, manifest, relative);
}

static BOOL
FVVerifyTree (NSString *root, NSDictionary *manifest, FVOperations *job)
{
  NSEnumerator *keys = [manifest keyEnumerator];
  NSString *relative;
  while ((relative = [keys nextObject]))
    if ([job cancelled]
        || !FVSnapshotMatches ([relative length] ? [root stringByAppendingPathComponent:relative]
                                                 : root,
                               manifest, relative))
      return NO;
  return YES;
}

/* Deletion is deliberately not transactional. Check each entry again and never
   follow links. New or changed entries stop removal; the private recovery path
   is returned to the user. The destination is already fully copied and synced.
   Entries are named relative to their opened parent and removed with unlinkat. */
static BOOL
FVRemoveVerifiedAt (int parent, const char *name, NSDictionary *manifest, NSString *relative,
                    FVOperations *job)
{
  struct stat st;
  if ([job cancelled] || fstatat (parent, name, &st, AT_SYMLINK_NOFOLLOW)
      || !FVSnapshotMatchesStat (st, manifest, relative))
    return NO;
  if (!S_ISDIR (st.st_mode))
    return unlinkat (parent, name, 0) == 0;
  int fd = openat (parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0)
    return NO;
  struct stat opened;
  if (fstat (fd, &opened) || opened.st_dev != st.st_dev || opened.st_ino != st.st_ino)
    {
      close (fd);
      return NO;
    }
  DIR *dir = fdopendir (fd);
  if (!dir)
    {
      close (fd);
      return NO;
    }
  /* Read the whole folder before removing anything from it. */
  NSMutableArray *names = [NSMutableArray array];
  struct dirent *entry;
  BOOL ok = YES;
  errno = 0;
  while ((entry = readdir (dir)))
    {
      if (!strcmp (entry->d_name, ".") || !strcmp (entry->d_name, ".."))
        continue;
      NSString *child = FVEntryName (entry->d_name);
      if (!child)
        {
          ok = NO;
          break;
        }
      [names addObject:child];
      errno = 0;
    }
  if (errno)
    ok = NO;
  NSUInteger i;
  for (i = 0; ok && i < [names count]; i++)
    {
      NSString *child = [names objectAtIndex:i];
      ok = FVRemoveVerifiedAt (fd, [child fileSystemRepresentation], manifest,
                               [relative stringByAppendingPathComponent:child], job);
    }
  closedir (dir);
  return ok && unlinkat (parent, name, AT_REMOVEDIR) == 0;
}

static BOOL
FVRemoveVerified (NSString *path, NSDictionary *manifest, NSString *relative, FVOperations *job)
{
  int parent = FVOpenParent (path);
  if (parent < 0)
    return NO;
  BOOL ok = FVRemoveVerifiedAt (parent, [[path lastPathComponent] fileSystemRepresentation],
                                manifest, relative, job);
  close (parent);
  return ok;
}

@implementation FVOperations

- (id)initWithKind:(NSString *)action
           sources:(NSArray *)paths
       destination:(NSString *)folder
            target:(id)receiver
{
  if ((self = [super init]))
    {
      kind = [action copy];
      sources = [paths copy];
      destination = [folder copy];
      target = RETAIN (receiver);
      notes = [[NSMutableArray alloc] init];
    }
  return self;
}

- (void)dealloc
{
  RELEASE (kind);
  RELEASE (sources);
  RELEASE (destination);
  RELEASE (target);
  RELEASE (policy);
  RELEASE (notes);
  RELEASE (currentName);
  DEALLOC;
}

- (void)cancel
{
  @synchronized (self)
  {
    cancelled = YES;
  }
}

- (BOOL)cancelled
{
  @synchronized (self)
  {
    return cancelled;
  }
}

/* What the progress window shows: the item being handled and how far along
   the whole operation is, in bytes where they were counted. */
- (void)report:(BOOL)force
{
  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  if (!force && now - lastReport < .1)
    return;
  lastReport = now;
  NSDictionary *progress = [NSDictionary dictionaryWithObjectsAndKeys:
      self, @"operation", kind, @"kind",
      [NSNumber numberWithUnsignedInteger:itemIndex], @"index",
      [NSNumber numberWithUnsignedInteger:[sources count]], @"count",
      currentName ? currentName : @"", @"name",
      destination ? destination : @"", @"destination",
      [NSNumber numberWithUnsignedLongLong:bytesDone], @"bytesDone",
      [NSNumber numberWithUnsignedLongLong:bytesTotal], @"bytesTotal",
      [NSNumber numberWithUnsignedLongLong:entriesDone], @"entriesDone",
      [NSNumber numberWithUnsignedLongLong:entriesTotal], @"entriesTotal",
      [NSNumber numberWithBool:preparing], @"preparing", nil];
  [target performSelectorOnMainThread:@selector (operationProgress:)
                           withObject:progress
                        waitUntilDone:NO];
}

- (void)copiedBytes:(unsigned long long)count
{
  bytesDone += count;
  [self report:NO];
}

- (void)copyingEntry:(NSString *)path
{
  entriesDone++;
  if ([NSDate timeIntervalSinceReferenceDate] - lastReport < .1)
    return;
  ASSIGN (currentName, [path lastPathComponent]);
  [self report:YES];
}

- (void)start
{
  [NSThread detachNewThreadSelector:@selector (run) toTarget:self withObject:nil];
}

+ (BOOL)validName:(NSString *)name
{
  return [name length] && ![name isEqual:@"."] && ![name isEqual:@".."] &&
         [name rangeOfString:@"/"].location == NSNotFound &&
         [name rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location == NSNotFound;
}

- (int)renameSource:(NSString *)source to:(NSString *)dest
{
  return FVRename (source, dest);
}

- (BOOL)transfer:(NSString *)source to:(NSString *)dest move:(BOOL)move error:(NSError **)error
{
  if ([self cancelled])
    return FVError (error, NSLocalizedString(@"Cancelled", nil));
  if (!FVRepresentablePath (source) || !FVRepresentablePath (dest))
    return FVError (error,
                    NSLocalizedString(@"Paths must be absolute and representable without embedded NUL characters", nil));
  NSString *parent = [[dest stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
  dest = [parent stringByAppendingPathComponent:[dest lastPathComponent]];
  NSString *realSource =
      [[source stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
  source = [realSource stringByAppendingPathComponent:[source lastPathComponent]];
  struct stat src, dst;
  if (lstat ([source fileSystemRepresentation], &src))
    return FVError (error, [NSString stringWithFormat:@"%@: %s", source, strerror (errno)]);
  if ([source isEqual:dest]
      || (!lstat ([dest fileSystemRepresentation], &dst) && src.st_dev == dst.st_dev
          && src.st_ino == dst.st_ino))
    return FVError (error, NSLocalizedString(@"Source and destination are the same file", nil));
  if (S_ISDIR (src.st_mode)
      && ([source isEqual:@"/"] || [parent isEqual:source] ||
          [parent hasPrefix:[source stringByAppendingString:@"/"]]))
    return FVError (error, NSLocalizedString(@"A folder cannot be placed inside itself", nil));
  if (move)
    {
      if ([self renameSource:source to:dest] == 0)
        {
          struct stat moved;
          if (!lstat ([dest fileSystemRepresentation], &moved) && moved.st_dev == src.st_dev
              && moved.st_ino == src.st_ino)
            return YES;
          if (FVRename (dest, source))
            return FVError (
                error,
                [NSString
                    stringWithFormat:
                        NSLocalizedString(@"Source identity changed during move; inspect retained destination %@", nil),
                        dest]);
          return FVError (error, NSLocalizedString(@"Source changed during move; restored without overwriting", nil));
        }
      if (errno != EXDEV)
        return FVError (error, [NSString stringWithFormat:@"%s.", strerror (errno)]);
      /* EXDEV: copy into the destination filesystem, verify, then remove source. */
    }
  NSString *stage = FVUnique (parent, @".fileviewer-copy");
  if (mkdir ([stage fileSystemRepresentation], 0700))
    return FVError (error, [NSString stringWithFormat:NSLocalizedString(@"Can’t write in “%@”: %s.", nil),
                                                      [parent lastPathComponent],
                                                      strerror (errno)]);
  NSString *payload = [stage stringByAppendingPathComponent:@"payload"];
  NSMutableDictionary *manifest = [NSMutableDictionary dictionary];
  BOOL ok = FVCopy (source, payload, self, manifest, [NSMutableSet set], @"", error);
  NSString *recovery = nil, *detached = nil;
  if (ok && [self cancelled])
    ok = FVError (error, NSLocalizedString(@"Cancelled before publication; source retained", nil));
  if (ok && move)
    {
      recovery
          = FVUnique ([source stringByDeletingLastPathComponent], @".fileviewer-move-recovery");
      detached = [recovery stringByAppendingPathComponent:@"original"];
      if (mkdir ([recovery fileSystemRepresentation], 0700) || FVRename (source, detached))
        {
          rmdir ([recovery fileSystemRepresentation]);
          recovery = nil;
          detached = nil;
          ok = FVError (error, NSLocalizedString(@"Cannot secure source for cross-filesystem move; source retained", nil));
        }
      else if (!FVVerifyTree (detached, manifest, self))
        ok = FVError (error, NSLocalizedString(@"Source changed or move cancelled after copy; source retained", nil));
    }
  if (ok && FVRename (payload, dest))
    ok = FVError (error, [NSString stringWithFormat:NSLocalizedString(@"Cannot publish copy: %s", nil), strerror (errno)]);
  if (detached)
    {
      if (!ok)
        {
          if (FVRename (detached, source))
            [notes addObject:[NSString stringWithFormat:NSLocalizedString(@"The original of “%@” is kept at %@ "
                                                        @"because its old name is now taken. "
                                                        @"Move it back yourself.", nil),
                                                        [source lastPathComponent], detached]];
        }
      else if (!FVRemoveVerified (detached, manifest, @"", self))
        {
          ok = FVError (
              error,
              [NSString
                  stringWithFormat:NSLocalizedString(@"Copy completed at %@, but source removal stopped (changed "
                                   @"file, cancellation, or permissions). Remaining source data is "
                                   @"at %@. Inspect both locations before cleanup.", nil),
                                   dest, detached]);
        }
      rmdir ([recovery fileSystemRepresentation]);
    }
  NSError *cleanup = nil;
  if (![[NSFileManager defaultManager] removeItemAtPath:stage error:&cleanup])
    [notes addObject:[NSString stringWithFormat:NSLocalizedString(@"A temporary folder was left at %@ (%@). You "
                                                @"can remove it.", nil),
                                                stage, [cleanup localizedDescription]]];
  return ok;
}

/* The Trash: ~/.Trash, as the Dock's Recycler and Software have it
   (nextbsd/nextbsd#899). */
+ (NSString *)homeTrash
{
  /* For the tests, which must not touch the real one. */
  NSString *test = [[[NSProcessInfo processInfo] environment] objectForKey:@"WORKSPACE_TEST_TRASH"];
  if ([test isAbsolutePath])
    return test;
  return [NSHomeDirectory () stringByAppendingPathComponent:@".Trash"];
}

+ (BOOL)isInTrash:(NSString *)path
{
  return [path hasPrefix:[[self homeTrash] stringByAppendingString:@"/"]];
}

/* Make the Trash if it isn't there; NO if what is there isn't a folder of
   the user's own. Only they may look in it. */
+ (BOOL)prepareTrash:(NSError **)error
{
  const char *p = [[self homeTrash] fileSystemRepresentation];
  struct stat st;
  if (mkdir (p, 0700) && errno != EEXIST)
    return FVError (error, [NSString stringWithFormat:NSLocalizedString(@"The Trash can’t be made: %s.", nil),
                                                      strerror (errno)]);
  if (lstat (p, &st) || !S_ISDIR (st.st_mode) || st.st_uid != getuid ()
      || ((st.st_mode & 0077) && chmod (p, 0700)))
    return FVError (error, NSLocalizedString(@"The Trash must be a folder of your own, and not a link.", nil));
  return YES;
}

/* Rename source into the Trash as name, or "name 2" and on if it's taken. */
+ (BOOL)moveIntoTrash:(NSString *)source named:(NSString *)name
{
  NSString *base = [name stringByDeletingPathExtension], *ext = [name pathExtension];
  NSUInteger n;
  if (![base length])
    base = name, ext = @"";
  for (n = 1; n < 10000; n++)
    {
      NSString *try = name;
      if (n > 1)
        {
          try = [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)n];
          if ([ext length])
            try = [try stringByAppendingPathExtension:ext];
        }
      if (FVRename (source, [[self homeTrash] stringByAppendingPathComponent:try]) == 0)
        return YES;
      if (errno != EEXIST && errno != ENOTEMPTY)
        return NO;
    }
  return NO;
}

/* What an earlier Workspace or Software moved to ~/.local/share/Trash, with
   the name its .trashinfo has for it. */
+ (void)adoptOldTrash
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *old = [NSHomeDirectory () stringByAppendingPathComponent:@".local/share/Trash"];
  NSString *files = [old stringByAppendingPathComponent:@"files"];
  NSString *infos = [old stringByAppendingPathComponent:@"info"];
  NSArray *names = [fm contentsOfDirectoryAtPath:files error:NULL];
  NSUInteger i;
  /* There from the start, so Locations always has it. */
  if (![self prepareTrash:NULL] || names == nil)
    return;
  for (i = 0; i < [names count]; i++)
    {
      NSString *name = [names objectAtIndex:i], *shown = nil;
      NSString *info = [infos stringByAppendingPathComponent:
                                  [name stringByAppendingString:@".trashinfo"]];
      NSArray *lines = [[NSString stringWithContentsOfFile:info
                                                  encoding:NSUTF8StringEncoding
                                                     error:NULL] componentsSeparatedByString:@"\n"];
      NSUInteger j;
      for (j = 0; j < [lines count]; j++)
        if ([[lines objectAtIndex:j] hasPrefix:@"Path="])
          shown = [[[[lines objectAtIndex:j] substringFromIndex:5]
              stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] lastPathComponent];
      if (![shown length] || [shown isEqual:@"/"] || [shown isEqual:@"."] || [shown isEqual:@".."])
        shown = name;
      if ([self moveIntoTrash:[files stringByAppendingPathComponent:name] named:shown])
        unlink ([info fileSystemRepresentation]);
    }
  /* Each goes only if it's empty. */
  rmdir ([files fileSystemRepresentation]);
  rmdir ([infos fileSystemRepresentation]);
  rmdir ([old fileSystemRepresentation]);
}

+ (BOOL)trashPath:(NSString *)source error:(NSError **)error
{
  if (!FVRepresentablePath (source))
    return FVError (error, NSLocalizedString(@"Trash requires an absolute representable path", nil));
  NSString *root = [self homeTrash];
  struct stat src, trashStat;
  if (lstat ([source fileSystemRepresentation], &src)
      || stat ([[root stringByDeletingLastPathComponent] fileSystemRepresentation], &trashStat))
    return FVError (error, NSLocalizedString(@"Source or Trash filesystem is unavailable", nil));
  if (src.st_dev != trashStat.st_dev)
    return FVError (error, NSLocalizedString(@"Trash unavailable on this filesystem. No file was deleted; per-volume "
                           @"Trash is not implemented.", nil));
  NSString *resolved = [source stringByResolvingSymlinksInPath];
  if ([resolved isEqual:[root stringByResolvingSymlinksInPath]] ||
      [resolved hasPrefix:[[root stringByResolvingSymlinksInPath] stringByAppendingString:@"/"]] ||
      [root hasPrefix:[resolved stringByAppendingString:@"/"]])
    return FVError (error, NSLocalizedString(@"Cannot trash Trash or one of its ancestors/items", nil));
  if (![self prepareTrash:error])
    return NO;
  if (![self moveIntoTrash:source named:[source lastPathComponent]])
    return FVError (error, [NSString stringWithFormat:NSLocalizedString(@"Trash failed: %s. Source retained.", nil),
                                                      strerror (errno)]);
  return YES;
}

/* Delete for good. A folder that can't be written to (a build's, a git
   repository's) keeps what is in it, so one that won't go is made writable
   first, where it is the user's. */
+ (BOOL)deletePath:(NSString *)path error:(NSError **)error
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSDirectoryEnumerator *e;
  NSString *item;
  struct stat st;
  if ([fm removeItemAtPath:path error:NULL])
    return YES;
  if (lstat ([path fileSystemRepresentation], &st) == 0 && S_ISDIR (st.st_mode))
    {
      chmod ([path fileSystemRepresentation], st.st_mode | 0700);
      e = [fm enumeratorAtPath:path];
      while ((item = [e nextObject]) != nil)
        {
          const char *p = [[path stringByAppendingPathComponent:item] fileSystemRepresentation];
          if (lstat (p, &st) == 0 && S_ISDIR (st.st_mode) && (st.st_mode & 0700) != 0700)
            chmod (p, st.st_mode | 0700);
        }
    }
  return [fm removeItemAtPath:path error:error];
}

+ (BOOL)setOwner:(uid_t)owner
           group:(gid_t)group
     permissions:(mode_t)permissions
          ofPath:(NSString *)path
           error:(NSError **)error
{
  struct stat st;
  NSString *name = [path lastPathComponent];
  if (!FVRepresentablePath (path) || lstat ([path fileSystemRepresentation], &st))
    return FVError (error, [NSString stringWithFormat:NSLocalizedString(@"“%@” is no longer there.", nil), name]);
  if ((st.st_uid != owner || st.st_gid != group)
      && lchown ([path fileSystemRepresentation], st.st_uid != owner ? owner : (uid_t)-1,
                 st.st_gid != group ? group : (gid_t)-1))
    return FVError (error, errno == EPERM
        ? [NSString stringWithFormat:NSLocalizedString(@"You can’t change the owner or group of “%@”.", nil), name]
        : [NSString stringWithFormat:NSLocalizedString(@"The owner of “%@” couldn’t be changed: %s.", nil), name,
                                     strerror (errno)]);
  mode_t mode = (st.st_mode & 07000 & ~(st.st_uid != owner || st.st_gid != group ? 06000 : 0))
                | (permissions & 0777);
  if ((st.st_mode & 07777) == mode)
    return YES;
  if (S_ISLNK (st.st_mode))
    return FVError (error, NSLocalizedString(@"A symbolic link’s permissions can’t be changed.", nil));
  if (fchmodat (AT_FDCWD, [path fileSystemRepresentation], mode, 0))
    return FVError (error, errno == EPERM
        ? [NSString stringWithFormat:NSLocalizedString(@"You can’t change the permissions of “%@”.", nil), name]
        : [NSString stringWithFormat:NSLocalizedString(@"The permissions of “%@” couldn’t be changed: %s.", nil), name,
                                     strerror (errno)]);
  return YES;
}

- (BOOL)undoRecord:(NSDictionary *)record error:(NSError **)error
{
  NSString *current = [record objectForKey:@"current"],
           *original = [record objectForKey:@"original"];
  struct stat expected, actual;
  NSData *snapshot = [record objectForKey:@"snapshot"];
  if ([snapshot length] != sizeof (expected) || lstat ([current fileSystemRepresentation], &actual))
    return FVError (error, NSLocalizedString(@"Undo target is unavailable", nil));
  [snapshot getBytes:&expected length:sizeof (expected)];
  if (!FVSameStat (expected, actual) || expected.st_mode != actual.st_mode)
    return FVError (error, NSLocalizedString(@"Undo refused: the item changed since the operation", nil));
  BOOL folder = [[record objectForKey:@"type"] isEqual:@"mkdir"];
  NSString *holding
      = folder ? FVUnique ([current stringByDeletingLastPathComponent], @".fileviewer-undo")
               : original;
  if (FVRename (current, holding))
    return FVError (error,
                    [NSString stringWithFormat:NSLocalizedString(@"Undo failed without overwriting anything: %s", nil),
                                               strerror (errno)]);
  BOOL same = lstat ([holding fileSystemRepresentation], &actual) == 0;
  expected.st_ctim = actual.st_ctim; /* rename changes ctime */
  same = same && FVSameStat (expected, actual) && expected.st_mode == actual.st_mode;
  if (!same || (folder && rmdir ([holding fileSystemRepresentation])))
    {
      if (FVRename (holding, current))
        return FVError (
            error,
            [NSString stringWithFormat:NSLocalizedString(@"Undo stopped; inspect retained item at %@", nil), holding]);
      return FVError (error, NSLocalizedString(@"Undo refused: item changed or folder is no longer empty", nil));
    }
  return YES;
}

- (void)run
{
  CREATE_AUTORELEASE_POOL (pool);
  NSMutableArray *completed = [NSMutableArray array], *failed = [NSMutableArray array],
                 *skipped = [NSMutableArray array], *undo = [NSMutableArray array],
                 *placed = [NSMutableArray array];
  NSUInteger i;
  /* Count the bytes that will be copied, so the progress bar follows them.
     A move within one filesystem is a rename and counts by items. */
  unsigned long long *sizes = calloc ([sources count] + 1, sizeof (unsigned long long));
  unsigned long long *counts = calloc ([sources count] + 1, sizeof (unsigned long long));
  /* A restore (Rewind) is a copy out of a snapshot. */
  BOOL copies = [kind isEqual:@"copy"] || [kind isEqual:@"duplicate"]
                || [kind isEqual:@"restore"];
  if (copies || [kind isEqual:@"move"])
    {
      struct stat folder, item;
      BOOL haveFolder = destination && stat ([destination fileSystemRepresentation], &folder) == 0;
      preparing = YES;
      for (i = 0; i < [sources count] && ![self cancelled]; i++)
        {
          NSString *source = [sources objectAtIndex:i];
          if (![source isKindOfClass:[NSString class]]
              || lstat ([source fileSystemRepresentation], &item))
            continue;
          if (!copies && haveFolder && folder.st_dev == item.st_dev)
            continue;
          ASSIGN (currentName, [source lastPathComponent]);
          [self report:NO];
          sizes[i] = FVTreeSize (source, &counts[i], (volatile BOOL *)&cancelled);
          bytesTotal += sizes[i];
          entriesTotal += counts[i];
        }
      preparing = NO;
    }
  unsigned long long base = 0, entryBase = 0;
  for (i = 0; i < [sources count] && ![self cancelled];
       base += sizes[i], bytesDone = base, entryBase += counts[i], entriesDone = entryBase, i++)
    {
      id input = [sources objectAtIndex:i];
      NSString *source = [kind isEqual:@"undo"] ? [input objectForKey:@"current"] : input;
      itemIndex = i;
      ASSIGN (currentName, [source isKindOfClass:[NSString class]] ? [source lastPathComponent]
                                                                  : @"");
      [self report:YES];
      NSError *error = nil;
      BOOL ok = NO;
      if (!FVRepresentablePath (source))
        {
          [failed addObject:FVFailure ([source description], NSLocalizedString(@"The name can’t be used on this "
                                                                 @"file system.", nil))];
          continue;
        }
      NSString *undoDestination = nil;
      struct stat sourceBefore;
      BOOL hadSource = lstat ([source fileSystemRepresentation], &sourceBefore) == 0;
      if (!hadSource && ![kind isEqual:@"mkdir"])
        {
          [failed addObject:FVFailure (source, [NSString stringWithUTF8String:strerror (errno)])];
          continue;
        }
      if ([kind isEqual:@"undo"])
        ok = [self undoRecord:input error:&error];
      else if ([kind isEqual:@"trash"])
        ok = [[self class] trashPath:source error:&error];
      else if ([kind isEqual:@"delete"])
        ok = [[self class] deletePath:source error:&error];
      else if ([kind isEqual:@"mkdir"])
        ok = mkdir ([source fileSystemRepresentation], 0777) == 0;
      else
        {
          NSString *dest =
              [kind isEqual:@"rename"]
                  ? destination
                  : [destination stringByAppendingPathComponent:[source lastPathComponent]];
          NSString *backup = nil;
          if ([kind isEqual:@"duplicate"])
            dest = FVCopyName (destination, [source lastPathComponent]);
          else if (FVSameEntry (source, dest)
                   && ([kind isEqual:@"copy"] || [kind isEqual:@"move"]))
            {
              /* Pasted or dropped into its own folder: a copy behaves like
                 Duplicate and a move back into place quietly does nothing. */
              if ([kind isEqual:@"move"])
                continue;
              dest = FVCopyName (destination, [source lastPathComponent]);
            }
          else if (FVExists (dest))
            {
              struct stat a, b;
              if (lstat ([source fileSystemRepresentation], &a)
                  || lstat ([dest fileSystemRepresentation], &b))
                {
                  [failed addObject:FVFailure (source, NSLocalizedString(@"The item or the one it would replace "
                                                       @"changed before it could be handled.", nil))];
                  continue;
                }
              if ([source isEqual:dest] || (a.st_dev == b.st_dev && a.st_ino == b.st_ino))
                {
                  [failed addObject:FVFailure (source, NSLocalizedString(@"Source and destination are the same "
                                                       @"file.", nil))];
                  continue;
                }
              NSMutableDictionary *request = [NSMutableDictionary
                  dictionaryWithObjectsAndKeys:source, @"source", dest, @"destination", kind,
                                               @"kind",
                                               [NSNumber numberWithUnsignedInteger:
                                                             [sources count] - i - 1],
                                               @"remaining", nil];
              if (policy)
                [request setObject:policy forKey:@"choice"];
              else
                [target performSelectorOnMainThread:@selector (resolveConflict:)
                                         withObject:request
                                      waitUntilDone:YES];
              NSString *choice = [request objectForKey:@"choice"];
              if ([[request objectForKey:@"apply"] boolValue])
                {
                  RELEASE (policy);
                  policy = [choice copy];
                }
              if ([choice isEqual:@"skip"])
                {
                  [skipped addObject:source];
                  continue;
                }
              if ([choice isEqual:@"keep"] && [kind isEqual:@"restore"])
                dest = FVRestoredName (destination, [source lastPathComponent]);
              else if ([choice isEqual:@"keep"])
                {
                  NSUInteger n = 2;
                  NSString *original = dest;
                  do
                    {
                      dest = [original stringByAppendingFormat:@" %lu", (unsigned long)n++];
                    }
                  while (FVExists (dest));
                }
              else if ([choice isEqual:@"replace"] && [kind isEqual:@"restore"])
                {
                  /* Rewind's Replace: the item there now goes to the Trash,
                     where it can be fetched back, rather than staying beside
                     the restored one. */
                  if (![[self class] trashPath:dest error:&error])
                    {
                      [failed addObject:FVFailure (source, NSLocalizedString(@"The item there now couldn’t be "
                                                           @"moved to the Trash, so nothing "
                                                           @"was replaced.", nil))];
                      continue;
                    }
                }
              else if ([choice isEqual:@"replace"])
                {
                  backup = FVUnique ([dest stringByDeletingLastPathComponent],
                                     NSLocalizedString(@"Workspace replaced item", nil));
                  if (FVRename (dest, backup))
                    {
                      [failed addObject:FVFailure (source, NSLocalizedString(@"The existing item couldn’t be set "
                                                           @"aside, so nothing was replaced.", nil))];
                      continue;
                    }
                  [notes addObject:[NSString
                                       stringWithFormat:NSLocalizedString(@"The replaced “%@” is kept as “%@” in "
                                                        @"%@. Folders aren’t merged; remove it "
                                                        @"when you no longer need it.", nil),
                                                        [dest lastPathComponent],
                                                        [backup lastPathComponent],
                                                        [backup stringByDeletingLastPathComponent]]];
                }
              else
                {
                  [self cancel];
                  break;
                }
            }
          ok = [self transfer:source
                           to:dest
                         move:[kind isEqual:@"move"] || [kind isEqual:@"rename"]
                        error:&error];
          if (!ok && backup && !FVExists (dest))
            FVRename (backup, dest);
          if (ok && !backup && ([kind isEqual:@"move"] || [kind isEqual:@"rename"]))
            undoDestination = dest;
          if (ok)
            [placed addObject:dest];
        }
      if (ok)
        {
          [completed addObject:source];
          NSString *current = [kind isEqual:@"mkdir"] ? source : undoDestination;
          struct stat after;
          if (current && !lstat ([current fileSystemRepresentation], &after)
              && ([kind isEqual:@"mkdir"]
                  || (hadSource && !S_ISDIR (sourceBefore.st_mode)
                      && sourceBefore.st_dev == after.st_dev
                      && sourceBefore.st_ino == after.st_ino)))
            [undo
                insertObject:[NSDictionary
                                 dictionaryWithObjectsAndKeys:current, @"current", source,
                                                              @"original", kind, @"type",
                                                              [NSData dataWithBytes:&after
                                                                             length:sizeof (after)],
                                                              @"snapshot", nil]
                     atIndex:0];
        }
      else if ([self cancelled])
        /* Stopped part way: the item is left as it was, which is no failure to report. */
        [skipped addObject:source];
      else
        [failed addObject:FVFailure (source, error ? [error localizedDescription]
                                                   : [NSString stringWithUTF8String:strerror (errno)])];
    }
  NSDictionary *result = [NSDictionary
      dictionaryWithObjectsAndKeys:kind, @"kind", undo, @"undo", completed, @"completed",
                                   failed, @"failed", placed, @"placed",
                                   skipped, @"skipped", notes, @"notes",
                                   [NSNumber numberWithBool:[self cancelled]], @"cancelled", nil];
  free (sizes);
  free (counts);
  [target performSelectorOnMainThread:@selector (operationFinished:)
                           withObject:result
                        waitUntilDone:NO];
  RELEASE (pool);
}

@end
