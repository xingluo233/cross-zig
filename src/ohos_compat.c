#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <linux/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

int statx(int dirfd, const char *pathname, int flags, unsigned int mask, struct statx *buf)
{
    return (int)syscall(SYS_statx, (long)dirfd, pathname, (long)flags, (unsigned long)mask, buf);
}
