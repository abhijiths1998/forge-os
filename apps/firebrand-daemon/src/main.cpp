#include <cstdio>
#include <cstring>
#include <iostream>

#include "client.hpp"
#include "daemon.hpp"

static void usage() {
  std::cout << "firebrand-daemon " FORGE_GAMED_VERSION " - Firebrand daemon\n"
               "usage:\n"
               "  firebrand-daemon                        run the daemon\n"
               "  firebrand-daemon --call <method> [json] send one request, print the response\n"
               "  firebrand-daemon --watch                print daemon events\n"
               "  firebrand-daemon --version | --help\n";
}

int main(int argc, char** argv) {
  if (argc >= 2) {
    std::string a = argv[1];
    if (a == "--version" || a == "-V") {
      std::cout << "firebrand-daemon " FORGE_GAMED_VERSION "\n";
      return 0;
    }
    if (a == "--help" || a == "-h") {
      usage();
      return 0;
    }
    if (a == "--call") {
      if (argc < 3) {
        usage();
        return 2;
      }
      return fg::cmdCall(argv[2], argc >= 4 ? argv[3] : "");
    }
    if (a == "--watch") return fg::cmdWatch();
    std::cerr << "firebrand-daemon: unknown option " << a << "\n";
    usage();
    return 2;
  }
  fg::Daemon d;
  return d.run();
}
