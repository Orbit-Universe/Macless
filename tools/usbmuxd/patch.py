#!/usr/bin/env python3
"""Make usbmuxd never depend on a USB zero-length packet (ZLP) when uploading data to the phone.

A bulk message whose size is a multiple of the endpoint's packet size (512) is only terminated by a ZLP.
Over usbipd-win -> WSL2 the phone was seen gluing consecutive messages together ("asyncReadComplete,
message was too large (65536 bytes, max = 65535)"), which fits the ZLP being lost. Data that would give
such a size is sent as two TCP segments (n-1 bytes, then 1 byte) instead.
usage: patch.py <usbmuxd source>/src/device.c
"""
import sys
path = sys.argv[1]
s = open(path).read()
old = """		res = send_tcp(conn, TH_ACK, conn->ob_buf, size);
		if(res < 0) {
			connection_teardown(conn);
			return;
		}
		conn->tx_seq += size;
"""
new = """		// rnios: avoid messages that need a USB zero-length packet to terminate them
		int hdr = ((conn->dev->version < 2) ? 8 : (int)sizeof(struct mux_header)) + (int)sizeof(struct tcphdr);
		int first = (size > 1 && (hdr + size) % USB_PACKET_SIZE == 0) ? size - 1 : size;
		res = send_tcp(conn, TH_ACK, conn->ob_buf, first);
		if(res < 0) {
			connection_teardown(conn);
			return;
		}
		conn->tx_seq += first;
		if(first < size) {
			res = send_tcp(conn, TH_ACK, conn->ob_buf + first, size - first);
			if(res < 0) {
				connection_teardown(conn);
				return;
			}
			conn->tx_seq += size - first;
		}
"""
if s.count(old) != 1:
    sys.exit("patch.py: expected code not found exactly once; usbmuxd version changed?")
open(path, "w").write(s.replace(old, new))
