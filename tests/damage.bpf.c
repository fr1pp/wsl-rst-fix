// SPDX-License-Identifier: GPL-2.0-only
/*
 * Damages outgoing RSTs the way they are when they come from Windows. This has
 * the same arithmetic as the filter, so the tests can't show that it is right.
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

static __always_inline __u16 csum_fold(__u32 sum)
{
	sum = (sum & 0xffff) + (sum >> 16);
	sum = (sum & 0xffff) + (sum >> 16);
	return ~sum;
}

SEC("tc")
int damage_rst(struct __sk_buff *skb)
{
	void *data = (void *)(long)skb->data;
	void *data_end = (void *)(long)skb->data_end;
	struct ethhdr *eth = data;
	struct iphdr *ip = (void *)(eth + 1);
	struct tcphdr *tcp = (void *)(ip + 1);

	if ((void *)(tcp + 1) > data_end ||
	    eth->h_proto != bpf_htons(ETH_P_IP) || ip->ihl != 5 ||
	    ip->protocol != IPPROTO_TCP || !tcp->rst)
		return TC_ACT_UNSPEC;

	/* Leave the pseudo-header sum where the checksum should be. */
	tcp->check = ~csum_fold(
		bpf_csum_diff(NULL, 0, &ip->saddr, 2 * sizeof(ip->saddr),
			      bpf_htons(IPPROTO_TCP + sizeof(*tcp))));
	/* Sum from and store to 14 bytes before where that belongs. */
	tcp->dest = csum_fold(bpf_csum_diff(
		NULL, 0, (void *)&ip->ttl, (void *)(tcp + 1) - (void *)&ip->ttl,
		ip->frag_off));
	return TC_ACT_UNSPEC;
}

char LICENSE[] SEC("license") = "GPL";
