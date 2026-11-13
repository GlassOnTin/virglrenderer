/*
 * Copyright 2021 Google LLC
 * SPDX-License-Identifier: MIT
 */

#include "proxy_server.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include "server/render_protocol.h"

int
proxy_server_connect(struct proxy_server *srv)
{
   int client_fd = srv->client_fd;
   /* transfer ownership */
   srv->client_fd = -1;
   return client_fd;
}

void
proxy_server_destroy(struct proxy_server *srv)
{
   if (srv->pid >= 0) {
      kill(srv->pid, SIGKILL);

      siginfo_t siginfo = { 0 };
      waitid(P_PID, srv->pid, &siginfo, WEXITED);
   }

   if (srv->client_fd >= 0)
      close(srv->client_fd);

   free(srv);
}

static bool
proxy_server_fork(struct proxy_server *srv)
{
   int socket_fds[2];
   if (!proxy_socket_pair(socket_fds))
      return false;
   const int client_fd = socket_fds[0];
   const int remote_fd = socket_fds[1];

   pid_t pid = fork();
   if (pid < 0) {
      proxy_log("failed to fork proxy server");
      close(client_fd);
      close(remote_fd);
      return false;
   }

   if (pid > 0) {
      srv->pid = pid;
      srv->client_fd = client_fd;
      close(remote_fd);
   } else {
      close(client_fd);

      /* do not receive signals from terminal */
      setpgid(0, 0);

      char fd_str[16];
      snprintf(fd_str, sizeof(fd_str), "%d", remote_fd);

      /* for devenv without installing server */
      char *server_path = getenv("RENDER_SERVER_EXEC_PATH");

      /* Haven: locate the render server next to this binary (the app's
       * nativeLibraryDir) when no explicit path is set. */
      static char self_path[4096];
      if (!server_path) {
         ssize_t n = readlink("/proc/self/exe", self_path, sizeof(self_path) - 32);
         if (n > 0) {
            self_path[n] = '\0';
            char *slash = strrchr(self_path, '/');
            if (slash) {
               strcpy(slash + 1, "libvirgl_render_server.so");
               server_path = self_path;
            }
         }
      }

      char *const argv[] = {
         server_path ? server_path : RENDER_SERVER_EXEC_PATH,
         "--socket-fd",
         fd_str,
         NULL,
      };
      execv(argv[0], argv);

      proxy_log("failed to exec %s: %s", argv[0], strerror(errno));
      close(remote_fd);
      exit(-1);
   }

   return true;
}

static int
proxy_server_connect_socket_path(const char *path)
{
   struct sockaddr_un un = { 0 };
   if (strlen(path) >= sizeof(un.sun_path)) {
      proxy_log("render server socket path too long: %s", path);
      return -1;
   }

   int type = SOCK_SEQPACKET;
#ifdef __APPLE__
   type = SOCK_STREAM;
#endif
   const int fd = socket(AF_UNIX, type, 0);
   if (fd < 0) {
      proxy_log("failed to create render server socket: %s", strerror(errno));
      return -1;
   }
   fcntl(fd, F_SETFD, FD_CLOEXEC);

   un.sun_family = AF_UNIX;
   snprintf(un.sun_path, sizeof(un.sun_path), "%s", path);
   if (connect(fd, (const struct sockaddr *)&un, sizeof(un)) < 0) {
      proxy_log("failed to connect to render server socket %s: %s", path, strerror(errno));
      close(fd);
      return -1;
   }

   return fd;
}

static bool
proxy_server_init_fd(struct proxy_server *srv)
{
   /* the fd represents a connection to the server */
   srv->client_fd = proxy_renderer.cbs->get_server_fd(RENDER_SERVER_VERSION);
   if (srv->client_fd >= 0)
      return true;

   const char *socket_path = getenv("VIRGL_RENDER_SERVER_SOCKET");
   if (socket_path && socket_path[0] != '\0') {
      srv->client_fd = proxy_server_connect_socket_path(socket_path);
      if (srv->client_fd >= 0)
         return true;
   }

   return false;
}

struct proxy_server *
proxy_server_create(void)
{
   struct proxy_server *srv = calloc(1, sizeof(*srv));
   if (!srv)
      return NULL;

   srv->pid = -1;

   if (!proxy_server_init_fd(srv)) {
      /* start the render server on demand when the client does not provide a
       * server fd
       */
      if (!proxy_server_fork(srv)) {
         free(srv);
         return NULL;
      }
   }

   if (!proxy_socket_is_valid(srv->client_fd)) {
      proxy_log("invalid client fd type");
      close(srv->client_fd);
      free(srv);
      return NULL;
   }

   proxy_log("proxy server with pid %d", srv->pid);

   return srv;
}
