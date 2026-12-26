#include "wol/tr_wol.h"

#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void test_mac_and_packet(void) {
    uint8_t mac[6] = {0};
    assert(tr_wol_parse_mac("aa:bb:cc:dd:ee:ff", mac));
    assert(mac[0] == 0xaa && mac[5] == 0xff);
    assert(!tr_wol_parse_mac("00:00:00:00:00:00", mac));
    assert(!tr_wol_parse_mac("ff:ff:ff:ff:ff:ff", mac));
    assert(!tr_wol_parse_mac("aa:bb:cc:dd:ee", mac));
    assert(!tr_wol_parse_mac("aa:bb:cc:dd:ee:gg", mac));

    char norm[18];
    assert(tr_wol_normalize_mac("AA:BB:CC:DD:EE:FF", norm));
    assert(strcmp(norm, "AA:BB:CC:DD:EE:FF") == 0);

    uint8_t packet[TR_WOL_MAGIC_PACKET_LEN];
    assert(tr_wol_build_magic_packet(norm, packet));
    for (int i = 0; i < 6; ++i) assert(packet[i] == 0xff);
    for (int i = 1; i <= 16; ++i) {
        assert(memcmp(packet + i * 6, (const uint8_t[]){0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff}, 6) == 0);
    }
}

static void test_subnet_and_broadcast_rules(void) {
    uint32_t ip = 0, net = 0, bcast = 0;
    int pref = 0;
    char out[16], cidr[20];
    assert(tr_wol_parse_ipv4("192.168.1.42", &ip));
    tr_wol_format_ipv4(ip, out);
    assert(strcmp(out, "192.168.1.42") == 0);
    assert(tr_wol_compute_subnet(ip, (~0u) << 8, &net, &bcast, &pref, cidr));
    assert(net == 0xc0a80100u && bcast == 0xc0a801ffu && pref == 24);
    assert(strcmp(cidr, "192.168.1.0/24") == 0);
    assert(tr_wol_is_valid_broadcast_ipv4("192.168.1.255"));
    assert(tr_wol_is_valid_broadcast_ipv4("255.255.255.255"));
    assert(!tr_wol_is_valid_broadcast_ipv4("127.0.0.1"));
    assert(!tr_wol_is_valid_broadcast_ipv4("not-an-ip"));

    tr_lan_iface_t lans[1];
    memset(lans, 0, sizeof(lans));
    snprintf(lans[0].name, sizeof(lans[0].name), "eth0");
    snprintf(lans[0].mac, sizeof(lans[0].mac), "aa:bb:cc:dd:ee:ff");
    snprintf(lans[0].ip, sizeof(lans[0].ip), "192.168.1.42");
    snprintf(lans[0].broadcast, sizeof(lans[0].broadcast), "192.168.1.255");
    snprintf(lans[0].subnet, sizeof(lans[0].subnet), "192.168.1.0/24");
    assert(tr_wol_is_allowed_local_broadcast("192.168.1.255", lans, 1));
    assert(tr_wol_is_allowed_local_broadcast("255.255.255.255", lans, 1));
    assert(!tr_wol_is_allowed_local_broadcast("10.0.0.255", lans, 1));
    assert(!tr_wol_is_allowed_local_broadcast("192.168.1.255", NULL, 0));
}

static void test_lan_send_validation(void) {
    tr_lan_iface_t lans[16];
    size_t n = tr_wol_active_lan_interfaces(lans, 16);
    assert(n <= 16);

    char err[192];
    int status = 0;
    assert(tr_wol_send_magic_packet("not-a-mac", NULL, lans, n, err, sizeof(err), &status) != 0);
    assert(status == 400);
    assert(tr_wol_send_magic_packet("aa:bb:cc:dd:ee:ff", "10.0.0.255", lans, n,
                                    err, sizeof(err), &status) != 0);
    assert(status == 400 || n > 0);
}

int main(void) {
    test_mac_and_packet();
    test_subnet_and_broadcast_rules();
    test_lan_send_validation();
    printf("test_wol: PASS\n");
    return 0;
}
