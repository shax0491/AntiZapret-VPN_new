#!/usr/bin/env -S python3 -u
# -*- coding: utf-8 -*-

import re,subprocess,time,argparse,threading,os
from ipaddress import IPv4Network
from dnslib import DNSRecord,RCODE,QTYPE,A
from dnslib.server import DNSServer,DNSHandler,BaseResolver,DNSLogger,TCPServer

class ProxyResolver(BaseResolver):
    def __init__(self,dns,dns_port,dns_timeout,fake_cidr,dns_ttl,expire):
        self._env=os.environ.copy()
        self.ip_pool={str(x) for x in IPv4Network(fake_cidr).hosts()}
        self.ip_map={}
        # Loading existing fake IP mapping
        mapping=subprocess.run(["/usr/sbin/nft","list","map","ip","antizapret","mapping"],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,env=self._env)
        if mapping.returncode:
            subprocess.run(["/usr/sbin/nft","add","table","ip","antizapret"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,env=self._env)
            subprocess.run(["/usr/sbin/nft","add","map","ip","antizapret","mapping","{","type","ipv4_addr",":","ipv4_addr",";","size","131072",";","}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
        subprocess.run(["/usr/sbin/nft","add","set","ip","antizapret","direct","{","type","ipv4_addr",";","size","131072",";","}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,env=self._env)
        self._direct=set()
        self._direct_ts=0
        self._direct_mtime=0
        warp_ips=set()
        warp=subprocess.run(["/usr/sbin/nft","list","set","ip","antizapret","warp"],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,env=self._env)
        if warp.returncode:
            subprocess.run(["/usr/sbin/nft","add","table","ip","antizapret"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,env=self._env)
            subprocess.run(["/usr/sbin/nft","add","set","ip","antizapret","warp","{","type","ipv4_addr",";","size","131072",";","}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
        else:
            warp_ips.update(re.findall(r"\d+\.\d+\.\d+\.\d+",warp.stdout))
        direct_ips=set(re.findall(r"\d+\.\d+\.\d+\.\d+",self.nft("list","set","ip","antizapret","direct")))
        now=time.time()
        for fake_ip,real_ip in re.findall(r"(\d+\.\d+\.\d+\.\d+)\s*:\s*(\d+\.\d+\.\d+\.\d+)",mapping.stdout):
            if not self.mapping_ip(real_ip,fake_ip,now,"direct" if fake_ip in direct_ips else "warp" if fake_ip in warp_ips else None):
                print("Restarting: Invalid loaded fake IP mapping")
                try:
                    subprocess.run(["/usr/sbin/nft","flush","map","ip","antizapret","mapping"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
                    subprocess.run(["/usr/sbin/nft","flush","set","ip","antizapret","warp"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
                    subprocess.run(["/usr/sbin/nft","flush","set","ip","antizapret","direct"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
                finally:
                    os._exit(1)
        print(f"Loaded: {len(self.ip_map)} fake IPs")
        self.dns=dns
        self.dns_port=dns_port
        self.dns_timeout=dns_timeout
        self.dns_ttl=dns_ttl
        self.expire=expire
        self.lock=threading.Lock()
        # Start thread for expire fake IP mapping
        threading.Thread(target=self.expire_mapping_worker,daemon=True).start()

    def nft(self,*args):
        return subprocess.run(["/usr/sbin/nft",*args],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,env=self._env).stdout

    def get_fake_ip(self,real_ip,now,kind):
        """kind - набор nft, в который попадает фиктивный адрес: warp, direct или None (обычный домен)."""
        with self.lock:
            entry=self.ip_map.get((real_ip,kind))
            if entry:
                entry["used"]=now
                return entry["fake_ip"]
            if not self.ip_pool:
                print("Error: No fake IP left in IP pool")
                return None
            fake_ip=self.ip_pool.pop()
            self.ip_map[(real_ip,kind)]={"fake_ip": fake_ip,"used": now}
        try:
            if kind:
                subprocess.run(["/usr/sbin/nft","add","element","ip","antizapret",kind,"{",fake_ip,"}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
            subprocess.run(["/usr/sbin/nft","add","element","ip","antizapret","mapping","{",fake_ip,":",real_ip,"}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
        except Exception as e:
            print(f"Error: {e} (real_ip={real_ip} fake_ip={fake_ip} kind={kind})")
            with self.lock:
                del self.ip_map[(real_ip,kind)]
                self.ip_pool.add(fake_ip)
            if kind:
                subprocess.run(["/usr/sbin/nft","delete","element","ip","antizapret",kind,"{",fake_ip,"}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,env=self._env)
            subprocess.run(["/usr/sbin/nft","delete","element","ip","antizapret","mapping","{",fake_ip,"}"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,env=self._env)
            return None
        #print(f"Mapping: {fake_ip} to {real_ip} kind={kind}")
        return fake_ip

    def mapping_ip(self,real_ip,fake_ip,now,kind):
        if self.ip_map.get((real_ip,kind)):
            print(f"Error: Real IP {real_ip} already mapped")
            return False
        if fake_ip not in self.ip_pool:
            print(f"Error: Fake IP {fake_ip} not in IP pool")
            return False
        self.ip_pool.discard(fake_ip)
        self.ip_map[(real_ip,kind)]={"fake_ip": fake_ip,"used": now}
        #print(f"Mapping: {fake_ip} to {real_ip} kind={kind}")
        return True

    def expire_mapping_worker(self):
        while True:
            time.sleep(min(self.expire,3600))
            try:
                self.expire_mapping()
            except Exception as e:
                print(f"Error: {e}")
                print("Restarting: Expire fake IP mapping failed")
                try:
                    subprocess.run(["/usr/sbin/nft","flush","map","ip","antizapret","mapping"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
                    subprocess.run(["/usr/sbin/nft","flush","set","ip","antizapret","warp"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
                    subprocess.run(["/usr/sbin/nft","flush","set","ip","antizapret","direct"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
                finally:
                    os._exit(2)

    def active_ips(self):
        """Адреса из живых соединений conntrack; None - проверить не удалось."""
        try:
            r=subprocess.run(["/usr/sbin/conntrack","-L","-f","ipv4"],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,timeout=30,check=True,env=self._env)
        except (OSError,subprocess.SubprocessError) as e:
            print(f"Error: conntrack: {e}")
            return None
        return set(re.findall(r"dst=(\d+\.\d+\.\d+\.\d+)",r.stdout))

    def expire_mapping(self):
        active=self.active_ips()
        if active is None:
            return
        with self.lock:
            now=time.time()
            expired=[]
            kind_ips={"warp": [],"direct": []}
            mapping_ips=[]
            for (real_ip,kind),entry in self.ip_map.items():
                if now - entry["used"] > self.expire and entry["fake_ip"] not in active:
                    expired.append((real_ip,kind,entry["fake_ip"]))
            for real_ip,kind,fake_ip in expired:
                self.ip_pool.add(fake_ip)
                del self.ip_map[(real_ip,kind)]
                if kind:
                    kind_ips[kind].append(fake_ip)
                mapping_ips.append(fake_ip)
                #print(f"Unmapping: {fake_ip} to {real_ip} kind={kind}")
        if expired:
            rules=[]
            for kind,ips in kind_ips.items():
                if ips:
                    rules.append("delete element ip antizapret "+kind+" { "+", ".join(ips)+" }")
            rules.append("delete element ip antizapret mapping { "+", ".join(mapping_ips)+" }")
            subprocess.run(["/usr/sbin/nft","-f","-"],input="\n".join(rules).encode(),stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,env=self._env)
            print(f"Expired: {len(expired)} fake IPs")

    DIRECT_LIST="/root/antizapret/result/include-direct-hosts.txt"

    def is_direct(self,qname):
        """Домен из include-direct-hosts (с поддоменами): его IPv4 выходят с нативного IP узла, мимо Proton/WARP."""
        now=time.time()
        if now-self._direct_ts>10:
            self._direct_ts=now
            try:
                mt=os.stat(self.DIRECT_LIST).st_mtime
                if mt!=self._direct_mtime:
                    with open(self.DIRECT_LIST,encoding="utf-8") as f:
                        self._direct={l.strip().lower() for l in f if l.strip() and not l.startswith("#")}
                    self._direct_mtime=mt
            except OSError:
                self._direct=set()
        if not self._direct:
            return False
        name=qname.rstrip(".").lower()
        while name:
            if name in self._direct:
                return True
            _,_,name=name.partition(".")
        return False

    def resolve(self,request,handler):
        kind="direct" if self.is_direct(str(request.q.qname)) else "warp" if handler.server.warp else None
        if request.q.qtype==QTYPE.AAAA:
            # Клиентам только IPv4: Fake-IPv6 (fd00:30::) убран 25.12 - Chrome/Edge считали его локальной сетью и резали загрузку (LNA)
            return request.reply()
        try:
            if handler.protocol=="udp":
                data=request.send(self.dns,self.dns_port,timeout=self.dns_timeout)
            else:
                data=request.send(self.dns,self.dns_port,tcp=True,timeout=self.dns_timeout)
            reply=DNSRecord.parse(data)
            if request.q.qtype==QTYPE.A:
                now=time.time()
                for record in reply.rr:
                    record.ttl=self.dns_ttl
                    if record.rtype!=QTYPE.A:
                        continue
                    real_ip=str(record.rdata)
                    fake_ip=self.get_fake_ip(real_ip,now,kind)
                    if not fake_ip:
                        reply=request.reply()
                        reply.header.rcode=RCODE.SERVFAIL
                        return reply
                    record.rdata=A(fake_ip)
        except Exception as e:
            print(f"Error: {e} (qname={request.q.qname} qtype={QTYPE[request.q.qtype]} protocol={handler.protocol})")
            reply=request.reply()
            reply.header.rcode=RCODE.SERVFAIL
        return reply

if __name__=="__main__":
    p=argparse.ArgumentParser(description="DNS Proxy")
    p.add_argument("--dns",default="127.3.3.3:53",help="Upstream DNS server:port (default: 127.3.3.3:53)")
    p.add_argument("--dns-timeout",type=float,default=5,help="Upstream DNS timeout (default: 5s)")
    p.add_argument("--fake-cidr",default="198.18.0.0/15",help="Fake IP CIDR (default: 198.18.0.0/15)")
    p.add_argument("--dns-ttl",type=int,default=300,help="TTL in seconds for A records (default: 300)")
    p.add_argument("--expire",type=int,default=86400,help="Seconds of inactivity before fake IP is removed, active connections are kept (default: 86400)")
    p.add_argument("--proxy",default="127.4.4.4:53",help="Local Fake IP proxy listen address:port (default: 127.4.4.4:53)")
    p.add_argument("--warp",default="127.5.5.5:53",help="Local WARP proxy listen address:port (default: 127.5.5.5:53)")
    p.add_argument("--log",default="truncated,error",help="Log hooks to enable (default: +truncated,+error,-request,-reply,-recv,-send,-data)")
    p.add_argument("--log-prefix",action="store_true",default=False,help="Log prefix (timestamp/handler/resolver) (default: False)")
    args=p.parse_args()
    args.dns,_,args.dns_port=args.dns.partition(":")
    args.dns_port=int(args.dns_port or 53)
    args.proxy,_,args.proxy_port=args.proxy.partition(":")
    args.proxy_port=int(args.proxy_port or 53)
    args.warp,_,args.warp_port=args.warp.partition(":")
    args.warp_port=int(args.warp_port or 53)
    TCPServer.request_queue_size=128
    print("Starting...")
    resolver=ProxyResolver(args.dns,args.dns_port,args.dns_timeout,args.fake_cidr,args.dns_ttl,args.expire)
    logger=DNSLogger(args.log,prefix=args.log_prefix)
    def start_server(address,port,tcp=False):
        server=DNSServer(resolver,port=port,address=address,tcp=tcp,logger=logger,handler=DNSHandler)
        server.server.warp=address==args.warp
        server.start_thread()
        return server
    udp_server=start_server(args.proxy,args.proxy_port)
    tcp_server=start_server(args.proxy,args.proxy_port,tcp=True)
    print(f"Started proxy resolver {args.proxy}:{args.proxy_port} -> {args.dns}:{args.dns_port}")
    udp_warp=start_server(args.warp,args.warp_port)
    tcp_warp=start_server(args.warp,args.warp_port,tcp=True)
    print(f"Started WARP resolver {args.warp}:{args.warp_port} -> {args.dns}:{args.dns_port}")
    while all(s.thread.is_alive() for s in (udp_server,tcp_server,udp_warp,tcp_warp)):
        time.sleep(1)
    print("Restarting: A server thread died")
    os._exit(3)
