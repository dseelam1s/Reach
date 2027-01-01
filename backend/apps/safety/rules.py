"""Who may reach whom. Every delivery path asks here first."""
import time

from bitchat.models import PeerSetting


def is_blocked(receiver, sender) -> bool:
    """True if [receiver] blocked [sender]. Senders are never told."""
    return PeerSetting.objects.filter(
        owner_pubkey=receiver, peer_pubkey=sender, blocked=True).exists()


# Sent like messages, but nothing a person should be notified about.
_SILENT_TYPES = {'delete', 'read_receipt', 'mesh_receipt'}


def wants_push(receiver, sender, message_type) -> bool:
    """True if a message of this type should make [receiver]'s phone ring."""
    return message_type not in _SILENT_TYPES and not is_muted(receiver, sender)


def is_muted(receiver, sender) -> bool:
    """True if [receiver] wants no message notifications from [sender]."""
    return PeerSetting.objects.filter(
        owner_pubkey=receiver, peer_pubkey=sender,
        muted_until__gt=int(time.time())).exists()


def muted_by(chat) -> set:
    """Everyone who muted [chat]. Groups are muted under their group id."""
    return set(PeerSetting.objects.filter(
        peer_pubkey=chat, muted_until__gt=int(time.time()),
    ).values_list('owner_pubkey', flat=True))
