#include <stdint.h>

#if defined(__linux__)
#include <ctype.h>
#include <dirent.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
  int32_t pid;
  int32_t ppid;
} proc_entry_t;

static int read_proc_ppid(int32_t pid, int32_t *out_ppid) {
  char path[64];
  snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  char buf[512];
  size_t n = fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  if (n == 0) return 0;
  buf[n] = '\0';
  // Format: "<pid> (<comm>) <state> <ppid> ..."
  // Find the LAST ')' because <comm> may contain spaces or parentheses.
  char *rparen = strrchr(buf, ')');
  if (!rparen) return 0;
  char state = 0;
  int ppid = 0;
  if (sscanf(rparen + 1, " %c %d", &state, &ppid) != 2) return 0;
  *out_ppid = (int32_t)ppid;
  return 1;
}

static void kill_descendants_linux(int32_t root_pid, int sig) {
  DIR *dir = opendir("/proc");
  if (!dir) return;
  proc_entry_t *entries = NULL;
  size_t count = 0;
  size_t cap = 0;
  struct dirent *de;
  while ((de = readdir(dir)) != NULL) {
    if (!isdigit((unsigned char)de->d_name[0])) continue;
    int32_t pid = (int32_t)atoi(de->d_name);
    if (pid <= 1) continue;
    int32_t ppid = 0;
    if (!read_proc_ppid(pid, &ppid)) continue;
    if (count == cap) {
      size_t new_cap = cap == 0 ? 128 : cap * 2;
      proc_entry_t *next = (proc_entry_t *)realloc(entries, new_cap * sizeof(proc_entry_t));
      if (!next) {
        free(entries);
        closedir(dir);
        return;
      }
      entries = next;
      cap = new_cap;
    }
    entries[count].pid = pid;
    entries[count].ppid = ppid;
    count++;
  }
  closedir(dir);
  if (!entries || count == 0) {
    free(entries);
    return;
  }

  // BFS from root_pid to collect all descendants in topological order.
  int32_t *queue = (int32_t *)malloc((count + 1) * sizeof(int32_t));
  unsigned char *seen = (unsigned char *)calloc(count, 1);
  if (queue && seen) {
    size_t head = 0, tail = 0;
    queue[tail++] = root_pid;
    while (head < tail) {
      int32_t cur = queue[head++];
      for (size_t i = 0; i < count; i++) {
        if (!seen[i] && entries[i].ppid == cur && entries[i].pid != root_pid) {
          seen[i] = 1;
          queue[tail++] = entries[i].pid;
        }
      }
    }
    // Signal deepest descendants first, skipping index 0 (root_pid).
    for (size_t i = tail; i > 1; i--) {
      kill((pid_t)queue[i - 1], sig);
    }
  }
  free(queue);
  free(seen);
  free(entries);
}

int32_t posoco_bash_kill_tree(int32_t pid, int32_t sig) {
  if (pid <= 1 || sig <= 0) return -1;
  kill_descendants_linux(pid, (int)sig);
  if (getpgid((pid_t)pid) == (pid_t)pid) {
    kill(-(pid_t)pid, (int)sig);
  }
  return kill((pid_t)pid, (int)sig) == 0 ? 0 : -1;
}

#elif defined(__APPLE__)
#include <libproc.h>
#include <signal.h>
#include <stdlib.h>
#include <unistd.h>

static void kill_descendants_macos(int32_t root_pid, int sig) {
  int bytes = proc_listallpids(NULL, 0);
  if (bytes <= 0) return;
  size_t count = (size_t)bytes / sizeof(pid_t) + 64;
  pid_t *pids = (pid_t *)malloc(count * sizeof(pid_t));
  if (!pids) return;
  int actual = proc_listallpids(pids, (int)(count * sizeof(pid_t)));
  if (actual <= 0) {
    free(pids);
    return;
  }
  size_t n = (size_t)actual;
  int32_t *ppids = (int32_t *)calloc(n, sizeof(int32_t));
  unsigned char *seen = (unsigned char *)calloc(n, 1);
  int32_t *queue = (int32_t *)malloc((n + 1) * sizeof(int32_t));
  if (ppids && seen && queue) {
    for (size_t i = 0; i < n; i++) {
      struct proc_bsdinfo info;
      if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &info, (int)sizeof(info)) > 0) {
        ppids[i] = (int32_t)info.pbi_ppid;
      }
    }
    size_t head = 0, tail = 0;
    queue[tail++] = root_pid;
    while (head < tail) {
      int32_t cur = queue[head++];
      for (size_t i = 0; i < n; i++) {
        if (!seen[i] && ppids[i] == cur && (int32_t)pids[i] != root_pid) {
          seen[i] = 1;
          queue[tail++] = (int32_t)pids[i];
        }
      }
    }
    for (size_t i = tail; i > 1; i--) {
      kill((pid_t)queue[i - 1], sig);
    }
  }
  free(queue);
  free(seen);
  free(ppids);
  free(pids);
}

int32_t posoco_bash_kill_tree(int32_t pid, int32_t sig) {
  if (pid <= 1 || sig <= 0) return -1;
  kill_descendants_macos(pid, (int)sig);
  if (getpgid((pid_t)pid) == (pid_t)pid) {
    kill(-(pid_t)pid, (int)sig);
  }
  return kill((pid_t)pid, (int)sig) == 0 ? 0 : -1;
}

#else
int32_t posoco_bash_kill_tree(int32_t pid, int32_t sig) {
  (void)pid;
  (void)sig;
  return 0;
}
#endif
