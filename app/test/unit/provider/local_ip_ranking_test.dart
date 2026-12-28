import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_isolates/util/network_interfaces.dart';

void main() {
  test('virtual interface detection identifies VPN and virtual adapters', () {
    expect(isVirtualInterfaceName('Tailscale'), isTrue);
    expect(isVirtualInterfaceName('wintun0'), isTrue);
    expect(isVirtualInterfaceName('vEthernet (WSL)'), isTrue);
    expect(isVirtualInterfaceName('wg0'), isTrue);
    expect(isVirtualInterfaceName('Wi-Fi'), isFalse);
    expect(isVirtualInterfaceName('Ethernet'), isFalse);
  });

  test('rankIpAddresses prioritizes physical LAN over virtual VPN interfaces', () {
    final ranked = rankIpAddresses(
      ['10.8.0.2', '192.168.0.15', '172.25.0.1'],
      null,
      virtualIps: {'10.8.0.2', '172.25.0.1'},
    );
    expect(ranked.first, '192.168.0.15');
    expect(ranked.last, '172.25.0.1');
  });
}
