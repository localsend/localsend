// Port zero requests an ephemeral socket, but peers need a stable advertised port.
bool isValidListeningPort(int port) => port >= 1 && port <= 65535;

int? parseListeningPort(String text) {
  final port = int.tryParse(text, radix: 10);
  return port != null && isValidListeningPort(port) ? port : null;
}
