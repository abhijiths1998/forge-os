// bellows toggle|start|stop|cancel|status  talk to the listening Bellows, or
//                                          (toggle, start) become it
// bellows [settings]                       the settings window
//
// The one that listens holds a lock on $XDG_RUNTIME_DIR/bellows/lock and
// answers on .../sock, so a `stop` that overtakes its `start` waits for it
// (hold-to-talk) instead of being lost.
#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#include "my_application.h"
#include "typer.h"

namespace {

// Sends `command`; prints the reply. False if nothing is listening.
bool send_command(const std::string& path, const char* command) {
  sockaddr_un addr = {};
  addr.sun_family = AF_UNIX;
  if (path.size() >= sizeof addr.sun_path) return false;
  strcpy(addr.sun_path, path.c_str());
  const int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd < 0) return false;
  if (connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0) {
    close(fd);
    return false;
  }
  std::string line = std::string(command) + "\n";
  char reply[128] = {};
  size_t got = 0;
  if (send(fd, line.data(), line.size(), MSG_NOSIGNAL) ==
      static_cast<ssize_t>(line.size())) {
    ssize_t n;
    while (got < sizeof reply - 1 &&
           (n = read(fd, reply + got, sizeof reply - 1 - got)) > 0) {
      got += n;
      if (memchr(reply, '\n', got) != nullptr) break;
    }
  }
  close(fd);
  if (got == 0) return false;
  fputs(reply, stdout);
  return true;
}

int run_app(int argc, char** argv) {
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}

}  // namespace

int main(int argc, char** argv) {
  const char* command = argc > 1 ? argv[1] : "settings";
  if (argc == 2 && strcmp(command, "__type") == 0) return bellows_type_main();
  if (argc <= 2 && strcmp(command, "settings") == 0) return run_app(argc, argv);

  const bool starts =
      strcmp(command, "toggle") == 0 || strcmp(command, "start") == 0;
  if (argc != 2 || !(starts || strcmp(command, "stop") == 0 ||
                     strcmp(command, "cancel") == 0 ||
                     strcmp(command, "status") == 0)) {
    fputs("usage: bellows toggle|start|stop|cancel|status|settings\n", stderr);
    return 2;
  }
  const char* runtime = getenv("XDG_RUNTIME_DIR");
  if (runtime == nullptr || *runtime != '/') {
    fputs("bellows: XDG_RUNTIME_DIR is not set\n", stderr);
    return 1;
  }
  const std::string dir = std::string(runtime) + "/bellows";
  mkdir(dir.c_str(), 0700);
  const std::string sock = dir + "/sock";
  if (send_command(sock, command)) return 0;

  const int lock =
      open((dir + "/lock").c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (lock < 0) {
    perror("bellows: lock");
    return 1;
  }
  if (flock(lock, LOCK_EX | LOCK_NB) != 0) {
    // One is starting (or leaving): wait for it.
    for (int i = 0; i < 150; i++) {
      usleep(20 * 1000);
      if (send_command(sock, command)) return 0;
      if (flock(lock, LOCK_EX | LOCK_NB) == 0) break;
    }
    if (flock(lock, LOCK_EX | LOCK_NB) != 0) {
      fputs("bellows: the running Bellows doesn't answer\n", stderr);
      return 1;
    }
  }
  if (!starts) {
    puts("idle");
    return 0;
  }
  unlink(sock.c_str());
  // The lock goes with the child, which lives on after this returns.
  const pid_t child = fork();
  if (child < 0) {
    perror("bellows: fork");
    return 1;
  }
  if (child > 0) return 0;
  setsid();
  const int null = open("/dev/null", O_RDWR);
  if (null >= 0) {
    dup2(null, STDIN_FILENO);
    dup2(null, STDOUT_FILENO);
    close(null);
  }
  return run_app(argc, argv);
}
