/* tools/gpu_matmul_client.c — NRW1 client for gpu_matmul_daemon (F4.3, opt-in/offline).
 * Sends A,B to running daemon, receives C, writes NRW1. No CUDA init.
 * Usage: gpu_matmul_client A.nrw B.nrw C.nrw [host] [port]
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <netinet/in.h>

typedef struct { uint64_t r,c; double *d; } Mat;

static int read_full(int fd, void *buf, size_t n){ char *p=buf; while(n){ ssize_t k=recv(fd,p,n,MSG_WAITALL); if(k<=0) return 0; p+=k; n-= (size_t)k; } return 1; }
static int write_full(int fd, const void *buf, size_t n){ const char *p=buf; while(n){ ssize_t k=send(fd,p,n,MSG_NOSIGNAL); if(k<=0) return 0; p+=k; n-= (size_t)k; } return 1; }

static int read_nrw(const char *path, Mat *m){
    FILE *f=fopen(path,"rb"); if(!f){perror(path); return 0;}
    char mg[4]; uint64_t r=0,c=0;
    if(fread(mg,1,4,f)!=4 || memcmp(mg,"NRW1",4)!=0){fprintf(stderr,"%s: not NRW1\n",path); fclose(f); return 0;}
    if(fread(&r,8,1,f)!=1 || fread(&c,8,1,f)!=1){fclose(f); return 0;}
    size_t n=(size_t)r*c; double *d=(double*)malloc(n*8); if(!d){fclose(f); return 0;}
    if(fread(d,8,n,f)!=n){fprintf(stderr,"%s: short data\n",path); free(d); fclose(f); return 0;}
    fclose(f); m->r=r; m->c=c; m->d=d; return 1;
}
static int write_nrw(const char *path, const Mat *m){
    FILE *f=fopen(path,"wb"); if(!f){perror(path); return 0;}
    fwrite("NRW1",1,4,f); fwrite(&m->r,8,1,f); fwrite(&m->c,8,1,f);
    fwrite(m->d,8,(size_t)m->r*m->c,f); fclose(f); return 1;
}

int main(int argc, char **argv){
    if(argc<4){ fprintf(stderr,"usage: %s A.nrw B.nrw C.nrw [host] [port]\n",argv[0]); return 2; }
    const char *host = argc>=5?argv[4]:"127.0.0.1";
    int port = argc>=6?atoi(argv[5]):19777;
    Mat A={0},B={0},C={0};
    if(!read_nrw(argv[1],&A) || !read_nrw(argv[2],&B)) return 2;
    if(A.c != B.r){ fprintf(stderr,"dim mismatch\n"); return 2; }
    C.r=A.r; C.c=B.c; C.d=(double*)malloc((size_t)C.r*C.c*8);
    if(!C.d){ fprintf(stderr,"oom\n"); return 3; }

    int fd=socket(AF_INET,SOCK_STREAM,0);
    if(fd<0){ perror("socket"); return 3; }
    struct sockaddr_in addr; memset(&addr,0,sizeof(addr));
    addr.sin_family=AF_INET; addr.sin_port=htons((uint16_t)port);
    if(inet_pton(AF_INET,host,&addr.sin_addr)<=0){ fprintf(stderr,"bad host %s\n",host); return 3; }
    if(connect(fd,(struct sockaddr*)&addr,sizeof(addr))<0){ perror("connect"); return 3; }

    uint64_t M=A.r,K=A.c,N=B.c;
    if(!write_full(fd,"NMM1",4) || !write_full(fd,&M,8) || !write_full(fd,&K,8) || !write_full(fd,&N,8)) {perror("send hdr"); return 3;}
    if(!write_full(fd,A.d,(size_t)M*K*8) || !write_full(fd,B.d,(size_t)K*N*8)) {perror("send data"); return 3;}

    char hdr[4]; uint32_t ok=0; double kms=0.0;
    if(!read_full(fd,hdr,4)) {fprintf(stderr,"short reply\n"); return 3;}
    if(memcmp(hdr,"NME1",4)==0){ uint32_t ml=0; read_full(fd,&ml,4); char *msg=(char*)calloc(ml+1,1); read_full(fd,msg,ml); fprintf(stderr,"daemon error: %s\n",msg); return 3; }
    if(memcmp(hdr,"NMR1",4)!=0){ fprintf(stderr,"bad reply magic\n"); return 3; }
    read_full(fd,&ok,4); read_full(fd,&kms,8);
    if(!read_full(fd,C.d,(size_t)M*N*8)) {fprintf(stderr,"short C\n"); return 3;}
    close(fd);
    if(!write_nrw(argv[3],&C)) return 3;
    printf("gpu_matmul_client: ok=%u M=%llu K=%llu N=%llu kernel_ms=%.6f -> %s\n", ok,
        (unsigned long long)M,(unsigned long long)K,(unsigned long long)N,kms,argv[3]);
    free(A.d); free(B.d); free(C.d); return 0;
}
