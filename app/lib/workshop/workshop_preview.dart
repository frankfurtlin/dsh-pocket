import 'package:archive/archive.dart';

import '../pets/pet_pack.dart';
import '../pets/pet_pack_validator.dart';
import 'workshop_models.dart';

/// Explicit local input, with no path or credential in page state. The PNG
/// snapshot is private; later changes to the caller's byte array cannot alter it.
final class WorkshopPreviewInput {
  const WorkshopPreviewInput.petIdle() : source = 'pet-idle';

  final String source;
}

/// The export already passed its full pet gate. Here only the requested preview
/// domain is narrower: the main idle cell, not the sheet or authored canvas.
void workshopCheckPetPreview(Archive archive) {
  final member = archive.files.where((file) => file.isFile && file.name == 'pack.json').single;
  if (member.size > petJsonCap) {
    workshopInvalid('workshop_body_too_large');
  }
  final output = OutputMemoryStream();
  member.writeContent(output);
  final json = decodePetJson(output.getBytes());
  if (json is! Map<String, Object?>) {
    workshopInvalid('workshop_bad_metadata');
  }
  final pack = PetPack.parse(json);
  final idle = pack.animations[pack.states['idle']!.first]!;
  if (idle.frameWidth > workshopPreviewSide ||
      idle.frameHeight > workshopPreviewSide ||
      idle.frameWidth * idle.frameHeight > workshopPreviewPixels) {
    workshopInvalid('workshop_preview_dimensions');
  }
}
