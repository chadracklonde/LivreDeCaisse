import 'member.dart';
import 'role.dart';

enum InviteStatus { pending, used }

class Invite {
  const Invite({
    required this.code,
    required this.email,
    required this.createdByUid,
    required this.role,
    this.status = InviteStatus.pending,
    this.bookIds = const [],
    this.interimFrom,
    this.interimUntil,
    this.claimedByUid,
  });

  final String code, email, createdByUid;
  final Role role;
  final InviteStatus status;
  final List<String> bookIds;
  final DateTime? interimFrom, interimUntil;
  final String? claimedByUid;

  Map<String, Object?> toMap() => {
        'email': email,
        'createdByUid': createdByUid,
        'role': role.name,
        'status': status.name,
        'bookIds': bookIds,
        'interimFrom': dateToMs(interimFrom),
        'interimUntil': dateToMs(interimUntil),
        'claimedByUid': claimedByUid,
      };

  factory Invite.fromMap(String code, Map<String, Object?> map) => Invite(
        code: code,
        email: map['email'] as String,
        createdByUid: map['createdByUid'] as String,
        role: Role.fromName(map['role'] as String),
        status: InviteStatus.values.byName(map['status'] as String),
        bookIds: List<String>.from(map['bookIds'] as List? ?? const []),
        interimFrom: dateFromMs(map['interimFrom']),
        interimUntil: dateFromMs(map['interimUntil']),
        claimedByUid: map['claimedByUid'] as String?,
      );
}
