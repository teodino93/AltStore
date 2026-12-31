// SPDX-License-Identifier: AGPL-3.0
// Local WireGuard reflector adapted from Jackson Coxson's em_proxy f710414
// and GambleGuy's restart handling (AltStore-Watch-WireGuard d853801).
use crate::GLOBAL_RUNTIME;
use boringtun::{
    noise::{Tunn, TunnResult, errors::WireGuardError},
    x25519::{PublicKey, StaticSecret},
};
use std::{
    io,
    net::{Ipv4Addr, SocketAddr},
    sync::Mutex,
    time::{Duration, Instant},
};
use tokio::{net::UdpSocket, task::JoinHandle};

static WORKER: Mutex<Option<JoinHandle<io::Result<()>>>> = Mutex::new(None);
const CLIENT: [u8; 4] = [10, 7, 0, 10];
const LOCAL_SERVICE: [u8; 4] = [10, 7, 0, 1];

/// # Safety
/// Both pointers must reference 32 readable bytes for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alt_wireguard_start(
    secret: *const u8,
    peer: *const u8,
    key_size: u32,
) -> bool {
    if secret.is_null() || peer.is_null() || key_size != 32 {
        return false;
    }
    let Ok(mut worker) = WORKER.lock() else {
        return false;
    };
    if worker.as_ref().is_some_and(|task| !task.is_finished()) {
        return true;
    }
    let Ok(socket) = std::net::UdpSocket::bind((Ipv4Addr::LOCALHOST, 51820)) else {
        return false;
    };
    if socket.set_nonblocking(true).is_err() {
        return false;
    }
    let _runtime = GLOBAL_RUNTIME.enter();
    let Ok(socket) = UdpSocket::from_std(socket) else {
        return false;
    };
    let private = StaticSecret::from(unsafe { *secret.cast::<[u8; 32]>() });
    let public = PublicKey::from(unsafe { *peer.cast::<[u8; 32]>() });
    let tunnel = Tunn::new(private, public, None, None, 0, None);
    *worker = Some(GLOBAL_RUNTIME.spawn(reflect(socket, tunnel)));
    true
}

#[unsafe(no_mangle)]
pub extern "C" fn alt_wireguard_stop() {
    if let Ok(mut worker) = WORKER.lock() {
        if let Some(task) = worker.take() {
            task.abort();
            // The next bind must wait until the old socket has been dropped.
            let _ = GLOBAL_RUNTIME.block_on(task);
        }
    }
}

fn reflect_ipv4(packet: &mut [u8]) -> bool {
    if packet.len() < 20 || packet[12..16] != CLIENT || packet[16..20] != LOCAL_SERVICE {
        return false;
    }
    // Swapping the two addresses preserves the IP and transport checksums.
    packet[12..16].copy_from_slice(&LOCAL_SERVICE);
    packet[16..20].copy_from_slice(&CLIENT);
    true
}

async fn reflect(socket: UdpSocket, mut tunnel: Tunn) -> io::Result<()> {
    let mut timer = tokio::time::interval(Duration::from_secs(1));
    timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut last_handshake: Option<Instant> = None;
    let mut authenticated_peer: Option<SocketAddr> = None;
    let mut datagram = [0; 4096];
    let mut decoded = [0; 4096];
    let mut outgoing = [0; 4096 + 64];
    loop {
        let (size, sender) = tokio::select! {
            result = socket.recv_from(&mut datagram) => result?,
            _ = timer.tick() => {
                if let (Some(peer), TunnResult::WriteToNetwork(response)) =
                    (authenticated_peer, tunnel.update_timers(&mut outgoing)) {
                    socket.send_to(response, peer).await?;
                }
                continue;
            }
        };
        if !sender.ip().is_loopback() || size == 0 || size == datagram.len() {
            continue;
        }
        let mut input = &datagram[..size];
        loop {
            match tunnel.decapsulate(Some(sender.ip()), input, &mut decoded) {
                TunnResult::WriteToNetwork(reply) => {
                    socket.send_to(reply, sender).await?;
                    input = &[];
                }
                TunnResult::WriteToTunnelV4(packet, _) => {
                    if reflect_ipv4(packet) {
                        authenticated_peer = Some(sender);
                        if let TunnResult::WriteToNetwork(reply) =
                            tunnel.encapsulate(packet, &mut outgoing)
                        {
                            socket.send_to(reply, sender).await?;
                        }
                    }
                    break;
                }
                TunnResult::Err(WireGuardError::NoCurrentSession) => {
                    // After suspension the WireGuard app can still have the previous session.
                    if last_handshake.is_none_or(|t| t.elapsed() >= Duration::from_secs(1)) {
                        last_handshake = Some(Instant::now());
                        if let TunnResult::WriteToNetwork(reply) =
                            tunnel.format_handshake_initiation(&mut outgoing, true)
                        {
                            socket.send_to(reply, sender).await?;
                        }
                    }
                    break;
                }
                _ => break,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::timeout;

    #[test]
    fn only_the_local_service_is_reflected() {
        let mut packet = [0; 20];
        assert!(!reflect_ipv4(&mut packet[..16]));
        packet[12..16].copy_from_slice(&CLIENT);
        assert!(!reflect_ipv4(&mut packet));
        packet[16..20].copy_from_slice(&LOCAL_SERVICE);
        assert!(reflect_ipv4(&mut packet));
        assert_eq!(packet[12..16], LOCAL_SERVICE);
        assert_eq!(packet[16..20], CLIENT);
        assert!(!reflect_ipv4(&mut packet));
    }

    fn key() -> StaticSecret {
        let mut bytes = [0; 32];
        getrandom::fill(&mut bytes).unwrap();
        StaticSecret::from(bytes)
    }

    async fn receive(socket: &UdpSocket, tunnel: &mut Tunn) -> Vec<u8> {
        let mut buf = [0; 2048];
        let mut output = [0; 2048];
        let n = timeout(Duration::from_secs(3), socket.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        match tunnel.decapsulate(None, &buf[..n], &mut output) {
            TunnResult::WriteToNetwork(response) => {
                socket.send(response).await.unwrap();
                vec![]
            }
            TunnResult::WriteToTunnelV4(packet, _) => packet.to_vec(),
            other => panic!("Unexpected response: {other:?}"),
        }
    }

    #[tokio::test]
    async fn local_round_trip_and_resume() {
        let client = key();
        let server = key();
        let client_public = PublicKey::from(&client);
        let mut phone = Tunn::new(client, PublicKey::from(&server), None, None, 1, None);
        let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let mut output = [0; 2048];
        let mut packet = [0u8; 24];
        packet[0] = 0x45;
        packet[3] = 24;
        packet[12..16].copy_from_slice(&CLIENT);
        packet[16..20].copy_from_slice(&LOCAL_SERVICE);
        packet[20..].copy_from_slice(b"test");

        for resumed in [false, true] {
            let reflector = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
            socket
                .connect(reflector.local_addr().unwrap())
                .await
                .unwrap();
            let remote = Tunn::new(server.clone(), client_public, None, None, 0, None);
            let worker = tokio::spawn(reflect(reflector, remote));
            let message = if resumed {
                phone.encapsulate(&packet, &mut output)
            } else {
                phone.format_handshake_initiation(&mut output, false)
            };
            let TunnResult::WriteToNetwork(data) = message else {
                panic!("Missing initial datagram")
            };
            socket.send(data).await.unwrap();
            assert!(receive(&socket, &mut phone).await.is_empty());
            if resumed {
                let mut buf = [0; 2048];
                let n = timeout(Duration::from_secs(3), socket.recv(&mut buf))
                    .await
                    .unwrap()
                    .unwrap();
                assert!(matches!(
                    phone.decapsulate(None, &buf[..n], &mut output),
                    TunnResult::Done
                ));
            }
            let TunnResult::WriteToNetwork(data) = phone.encapsulate(&packet, &mut output) else {
                panic!("Missing data packet");
            };
            socket.send(data).await.unwrap();
            let mut expected = packet;
            assert!(reflect_ipv4(&mut expected));
            assert_eq!(receive(&socket, &mut phone).await, expected);
            worker.abort();
            let _ = worker.await;
        }
    }
}
