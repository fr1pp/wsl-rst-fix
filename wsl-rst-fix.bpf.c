// SPDX-License-Identifier: GPL-2.0-only
/*
 * WSL mirrored networking sends TCP for 127.0.0.1 to Windows over loopback0.
 * When nothing listens there, the RST comes back with a wrong destination port,
 * so connect() hangs. https://github.com/microsoft/WSL/issues/10855
 *
 * The port has been overwritten by what matches a TCP checksum that was summed
 * and stored 14 bytes (an Ethernet header) too early.
 */
#include <stddef.h>
#include <linux/bpf.h>
#include <linux/if_ether.h>
#include <linux/in.h>
#include <linux/ip.h>
#include <linux/pkt_cls.h>
#include <linux/tcp.h>
#include <bpf/bpf_endian.h>
#include <bpf/bpf_helpers.h>

#define TCP_OFF (ETH_HLEN + sizeof(struct iphdr))

static __always_inline __u16 csum_fold(__u32 sum)
{
	sum = (sum & 0xffff) + (sum >> 16);
	sum = (sum & 0xffff) + (sum >> 16);
	return ~sum;
}

SEC("tc")
int repair_rst(struct __sk_buff *skb)
{
	void *data = (void *)(long)skb->data;
	void *data_end = (void *)(long)skb->data_end;
	struct ethhdr *eth = data;
	struct iphdr *ip = (void *)(eth + 1);
	struct tcphdr *tcp = (void *)(ip + 1);
	struct bpf_sock_tuple tuple = {};
	struct bpf_tcp_sock *tp;
	struct bpf_sock *sk;
	struct tcphdr repaired;
	__u16 seed, port, check;
	__u32 sum;
	int waiting;

	if ((void *)(tcp + 1) > data_end)
		return TC_ACT_UNSPEC;
	if (eth->h_proto != bpf_htons(ETH_P_IP) || ip->ihl != 5 ||
	    ip->protocol != IPPROTO_TCP ||
	    ip->saddr != bpf_htonl(INADDR_LOOPBACK) ||
	    ip->daddr != bpf_htonl(INADDR_LOOPBACK))
		return TC_ACT_UNSPEC;

	/* Answering a SYN, so it has neither options nor payload. */
	if (!tcp->rst || !tcp->ack || tcp->doff != 5 ||
	    ip->tot_len != bpf_htons(sizeof(*ip) + sizeof(*tcp)))
		return TC_ACT_UNSPEC;

	/*
	 * The real checksum was never stored, so the field still holds the sum
	 * of the pseudo-header.
	 */
	sum = bpf_csum_diff(NULL, 0, &ip->saddr, 2 * sizeof(ip->saddr),
			    bpf_htons(IPPROTO_TCP + sizeof(*tcp)));
	seed = ~csum_fold(sum);
	if (tcp->check != seed)
		return TC_ACT_UNSPEC;

	/*
	 * Computing the misplaced checksum again, now with itself in place of
	 * the port, gives back the port. It starts 14 bytes before the TCP
	 * header, at ip->frag_off.
	 */
	sum = bpf_csum_diff(NULL, 0, (void *)&ip->ttl,
			    (void *)(tcp + 1) - (void *)&ip->ttl, ip->frag_off);
	port = csum_fold(sum);

	/*
	 * Change nothing unless a socket is waiting for this answer, which an
	 * undamaged RST can also produce by chance.
	 */
	tuple.ipv4.saddr = ip->saddr;
	tuple.ipv4.daddr = ip->daddr;
	tuple.ipv4.sport = tcp->source;
	tuple.ipv4.dport = port;
	sk = bpf_sk_lookup_tcp(skb, &tuple, sizeof(tuple.ipv4),
			       BPF_F_CURRENT_NETNS, 0);
	if (!sk)
		return TC_ACT_UNSPEC;
	tp = bpf_tcp_sock(sk);
	/* The RST acknowledges the SYN, whose sequence number is snd_una. */
	waiting = tp && sk->state == BPF_TCP_SYN_SENT &&
		  tp->snd_una + 1 == bpf_ntohl(tcp->ack_seq);
	bpf_sk_release(sk);
	if (!waiting)
		return TC_ACT_UNSPEC;

	/* tcp->check already contributes the pseudo-header. */
	sum = bpf_csum_diff(NULL, 0, (void *)tcp, sizeof(*tcp), 0);
	sum = (__u16)~csum_fold(sum);
	check = csum_fold(sum + (__u16)~tcp->dest + port);

	repaired = *tcp;
	repaired.dest = port;
	repaired.check = check;
	bpf_skb_store_bytes(skb, TCP_OFF, &repaired, sizeof(repaired),
			    BPF_F_RECOMPUTE_CSUM);
	return TC_ACT_UNSPEC;
}

char LICENSE[] SEC("license") = "GPL";
