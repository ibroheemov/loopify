import 'package:betterloop/domain/usecases/usecase.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'restore_usecase_provider.dart';

class DeleteAccountNotifier extends AsyncNotifier<void> {
  bool _hasTriggeredDelete = false;

  @override
  Future<void> build() async {
    // No-op (or preload if needed)
  }

  Future<void> deleteAccount() async {
    _hasTriggeredDelete = true;

    final usecase = ref.read(deleteAccountUsecaseProvider);
    state = const AsyncLoading();

    final result = await usecase.call(NoParams());

    result.fold(
      (failure) => state = AsyncError(failure, StackTrace.current),
      (_) => state = const AsyncData(null),
    );
  }

  bool get hasTriggeredDelete => _hasTriggeredDelete;
}

final deleteAccountNotifierProvider =
    AsyncNotifierProvider<DeleteAccountNotifier, void>(
        () => DeleteAccountNotifier());
