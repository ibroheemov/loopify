import 'package:betterloop/models/goal.dart';
import 'package:betterloop/models/habit.dart';
import 'package:betterloop/models/habit_log.dart';
import 'package:betterloop/models/hive_icon.dart';
import 'package:betterloop/models/reminder.dart';
import 'package:betterloop/models/weekdays.dart';
import 'package:betterloop/services/habit_log_service.dart';
import 'package:betterloop/services/habit_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

abstract class UserRemoteDatasource {
  Future<void> backup();
  Future<void> restore();
  Future<Timestamp?> lastBackupTime();
  Future<void> deleteAccount();
}

/// Thrown when Firebase refuses to delete the account because the user's
/// sign-in session is too old; the caller must sign in again before retrying.
class RequiresRecentLoginException implements Exception {
  final String message;
  RequiresRecentLoginException(
      [this.message = 'Please sign out and sign back in, then try again.']);

  @override
  String toString() => message;
}

class UserRemoteDatasourceImpl implements UserRemoteDatasource {
  User? get user => FirebaseAuth.instance.currentUser;

  @override
  Future<void> backup() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) throw Exception("User not signed in");

      final firestore = FirebaseFirestore.instance;
      final habitsBox = await HabitService.getAllHabits();
      final logsBox = await HabitLogService.getAllHabitLogs();

      final userRef = firestore.collection('users').doc(user.uid);

      // Backup habits
      // final habits = habitsBox.values.toList();
      final habitBatch = firestore.batch();
      for (final habit in habitsBox) {
        habitBatch.set(
          userRef.collection('habits').doc(habit.id),
          {
            'id': habit.id,
            'title': habit.title,
            'icon': habit.icon.toJson(),
            'color': habit.color,
            'createdAt': habit.createdAt.toIso8601String(),
            'goal': habit.goal.toJson(),
            'weekdays': habit.weekdays.toJson(),
            'reminder': habit.reminder.toJson(),
          },
        );
      }

      // Backup logs
      final logBatch = firestore.batch();
      for (final log in logsBox) {
        final logId = '${log.habitId}_${log.completedAt.toIso8601String()}';
        logBatch.set(
          userRef.collection('habit_logs').doc(logId),
          {
            'habitId': log.habitId,
            'completedAt': log.completedAt.toIso8601String(),
            'progress': log.progress,
          },
        );
      }

      // Last back time
      await userRef.collection('backup').doc('metadata').set({
        'lastBackupTime': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      await habitBatch.commit();
      await logBatch.commit();
    } catch (e) {
      rethrow;
    }
  }

  @override
  Future<void> restore() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception("User not signed in");

    final firestore = FirebaseFirestore.instance;
    final habitsBox = await HabitService.openBox();
    final logsBox = await HabitLogService.openBox();

    final userRef = firestore.collection('users').doc(user.uid);

    // Fetch everything from the cloud first. Only once both reads have
    // succeeded do we touch local data, so a network failure here never
    // costs the user their local habits/logs.
    final habitSnap = await userRef.collection('habits').get();
    final logSnap = await userRef.collection('habit_logs').get();

    if (habitSnap.docs.isEmpty && logSnap.docs.isEmpty) {
      throw Exception("No backup found for this account");
    }

    await habitsBox.clear();
    await logsBox.clear();

    // Restore habits
    for (var doc in habitSnap.docs) {
      final data = doc.data();
      await habitsBox.put(
        data['id'],
        Habit(
          id: data['id'],
          title: data['title'],
          icon: HiveIcon.fromJson(data['icon']),
          color: data['color'],
          createdAt: DateTime.parse(data['createdAt']),
          goal: Goal.fromJson(data['goal']),
          weekdays: Weekdays.fromJson(data['weekdays']),
          reminder: Reminder.fromJson(data['reminder'] ?? {}),
        ),
      );
    }

    // Restore logs
    for (var doc in logSnap.docs) {
      final data = doc.data();
      await logsBox.add(HabitLog(
        habitId: data['habitId'],
        completedAt: DateTime.parse(data['completedAt']),
        progress: data['progress'],
      ));
    }
  }

  @override
  Future<Timestamp?> lastBackupTime() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception("User not signed in");

    try {
      final firestore = FirebaseFirestore.instance;
      final snapshot = await firestore
          .collection('users')
          .doc(user.uid)
          .collection('backup')
          .doc('metadata')
          .get();

      final lastBackupTime = snapshot.data()?['lastBackupTime'] as Timestamp?;
      return lastBackupTime;
    } catch (e) {
      rethrow;
    }
  }

  @override
  Future<void> deleteAccount() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception("User not signed in");

    final firestore = FirebaseFirestore.instance;
    final userRef = firestore.collection('users').doc(user.uid);

    // Best-effort cleanup of this user's cloud-backed-up data. We still
    // delete the auth account below even if this fails (e.g. offline),
    // since the account itself is what Apple's guidelines require we let
    // the user remove.
    try {
      final habitsSnap = await userRef.collection('habits').get();
      final logsSnap = await userRef.collection('habit_logs').get();

      final refsToDelete = [
        ...habitsSnap.docs.map((d) => d.reference),
        ...logsSnap.docs.map((d) => d.reference),
        userRef.collection('backup').doc('metadata'),
        userRef,
      ];

      // Firestore batches are capped at 500 writes, so chunk large accounts.
      const chunkSize = 450;
      for (var i = 0; i < refsToDelete.length; i += chunkSize) {
        final chunk = refsToDelete.skip(i).take(chunkSize);
        final batch = firestore.batch();
        for (final ref in chunk) {
          batch.delete(ref);
        }
        await batch.commit();
      }
    } catch (_) {
      // Swallow cleanup errors; account deletion below is what matters most.
    }

    try {
      await user.delete();
    } on FirebaseAuthException catch (e) {
      if (e.code == 'requires-recent-login') {
        throw RequiresRecentLoginException();
      }
      rethrow;
    }
  }
}
