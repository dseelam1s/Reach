"""Who may reach whom. Every delivery path asks here first."""
import time

from bitchat.models import PeerSetting


def is_blocked(receiver, sender) -> bool:
    """True if [receiver] blocked [sender]. Senders are never told."""
    return PeerSetting.objects.filter(
        owner_pubkey=receiver, peer_pubkey=sender, blocked=True).exists()


def is_muted(receiver, sender) -> bool:
    """True if [receiver] wants no message notifications from [sender]."""
    return PeerSetting.objects.filter(
        owner_pubkey=receiver, peer_pubkey=sender,
        muted_until__gt=int(time.time())).exists()
