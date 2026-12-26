enum ProjectRole {
  viewer,
  collaborator,
  editor,
  admin;

  bool get canEdit => this == editor || this == admin;
}
