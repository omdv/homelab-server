# QM v0.1.20: only add its local execution agent to the released base.
FROM ghcr.io/yc-software/qm/sandbox-base:ff2f9054af2c72d5f391960db9346dc6bf683f63@sha256:7c5d764fbfb36b702184c79103de3e0e45f0c15005ea29b2ba2c60fd2fedb80b
COPY agent.mjs /opt/qm/agent.mjs
ENV HOME=/root
WORKDIR /root
EXPOSE 8080
CMD ["node", "/opt/qm/agent.mjs"]
